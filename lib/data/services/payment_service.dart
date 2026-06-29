import 'dart:convert';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:midtrans_sdk/midtrans_sdk.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:webview_windows/webview_windows.dart';
import 'web_url_launcher.dart';

class PaymentService {
  final FirebaseFunctions _functions = FirebaseFunctions.instance;
  MidtransSDK? _midtrans;

  // Inisialisasi SDK (Hanya di Mobile)
  Future<void> initSDK() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform == TargetPlatform.windows)
      return; // Skip midtrans SDK on Windows

    _midtrans = await MidtransSDK.init(
      config: MidtransConfig(
        clientKey: 'YOUR_MIDTRANS_CLIENT_KEY', // PLACEHOLDER
        merchantBaseUrl:
            '', // Kosongkan karena kita pakai Cloud Functions untuk token
        colorTheme: ColorTheme(
          colorPrimary: const Color(0xFFFF9800), // Warna orange Dapur Mamma
          colorPrimaryDark: const Color(0xFFF57C00),
          colorSecondary: const Color(0xFFFF9800),
        ),
      ),
    );

    _midtrans?.setTransactionFinishedCallback((result) {
      if (kDebugMode) {
        print('Transaction Finished: ${result.status}');
      }
      // KRITIS: Jangan anggap result.status == 'success' sebagai bukti bayar.
      // Status asli harus dicek dari backend.
    });
  }

  /// Memulai proses pembayaran
  /// [orderIdDoc] adalah Document ID Firestore
  Future<void> startPayment(BuildContext context, String orderIdDoc) async {
    try {
      String snapToken = ''; // Initialize with empty string
      String? redirectUrl;

      // Use Manual HTTP Flow for both Windows AND Android to ensure reliability
      // Android Native SDK is currently buggy (lateinit property error), so we use Redirect URL flow.
      // NOTE: kIsWeb must be checked first because defaultTargetPlatform might throw/behave differently on Web
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.windows ||
              defaultTargetPlatform == TargetPlatform.android)) {
        final user = FirebaseAuth.instance.currentUser;
        if (user == null) throw Exception('User not logged in');

        // Get ID Token for authentication
        final idToken = await user.getIdToken();
        if (idToken == null) throw Exception('Failed to get ID Token');

        // Manual HTTP Request to Cloud Function
        // Assuming region 'us-central1' and project 'cake-mamma-13154'
        final url = Uri.parse(
          'https://us-central1-cake-mamma-13154.cloudfunctions.net/createMidtransTransaction',
        );

        final response = await http.post(
          url,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $idToken',
          },
          body: jsonEncode({
            // Cloud Functions 'onCall' expects data wrapped in 'data' key
            'data': {'orderId': orderIdDoc},
          }),
        );

        if (response.statusCode != 200) {
          // Try to parse error message if possible
          throw Exception(
            'Payment init failed (Code: ${response.statusCode}): ${response.body}',
          );
        }

        final responseData = jsonDecode(response.body);
        // onCall success response format: { "result": { ... } }
        final resultData = responseData['result'];
        if (resultData == null) {
          // Check for error in body
          throw Exception('Invalid response from server: ${response.body}');
        }

        snapToken = resultData['token'];
        redirectUrl = resultData['redirect_url'];
      } else {
        // --- IOS / WEB LOGIC ---
        // iOS might still work with sdk or cloud functions plugin, let's keep it standard for others
        final result = await _functions
            .httpsCallable('createMidtransTransaction')
            .call({'orderId': orderIdDoc});

        snapToken = result.data['token'];
        if (result.data is Map && result.data.containsKey('redirect_url')) {
          redirectUrl = result.data['redirect_url'];
        }
      }

      // 2. Tampilkan UI Snap / Redirect
      if (kIsWeb) {
        // Web logic: Open new tab
        if (redirectUrl != null) {
          openUrlWeb(redirectUrl);
        }
      } else if (defaultTargetPlatform == TargetPlatform.windows) {
        // Windows: Open In-App Dialog with WebView
        if (redirectUrl != null) {
          await showDialog(
            context: context,
            builder: (context) => _WindowsPaymentDialog(url: redirectUrl!),
          );
        }
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        // Android: Open Native WebView Dialog via custom MethodChannel
        if (redirectUrl != null) {
          const platform = MethodChannel('com.dapurmamma/browser');
          try {
            await platform.invokeMethod('openUrl', {'url': redirectUrl});
          } on PlatformException catch (e) {
            print("Failed to open URL: '${e.message}'.");
            // Fallback?
          }
        }
      } else {
        // Fallback for iOS
        if (_midtrans == null) await initSDK();
        _midtrans?.startPaymentUiFlow(token: snapToken);
      }
    } catch (e) {
      if (kDebugMode) {
        print('Payment Error: $e');
      }
      rethrow;
    }
  }
}

class _WindowsPaymentDialog extends StatefulWidget {
  final String url;
  const _WindowsPaymentDialog({required this.url});

  @override
  State<_WindowsPaymentDialog> createState() => _WindowsPaymentDialogState();
}

class _WindowsPaymentDialogState extends State<_WindowsPaymentDialog> {
  final _controller = WebviewController();
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();
    initWebView();
  }

  Future<void> initWebView() async {
    try {
      await _controller.initialize();
      await _controller.loadUrl(widget.url);
      if (mounted) {
        setState(() {
          _isInitialized = true;
        });
      }
    } catch (e) {
      if (kDebugMode) {
        print('WebView Init Error: $e');
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return Dialog(
        insetPadding: const EdgeInsets.all(20),
        child: Container(
          width: 1000,
          height: 800,
          alignment: Alignment.center,
          child: const CircularProgressIndicator(),
        ),
      );
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 1000,
          height: 800,
          child: Stack(
            children: [
              Webview(_controller),
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  icon: const Icon(Icons.close, color: Colors.black),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
