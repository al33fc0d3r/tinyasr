import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import 'ui/app_controller.dart';
import 'ui/features/home/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();

  FlutterError.onError = (FlutterErrorDetails details) {
    FlutterError.presentError(details);
    controller.logGlobalError(
      'flutter_error',
      details.exception,
      details.stack,
    );
  };

  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    controller.logGlobalError('platform_dispatcher_error', error, stack);
    return true;
  };

  controller.init();
  runApp(MeasureApp(controller: controller));
}

class MeasureApp extends StatelessWidget {
  const MeasureApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ASR Measure',
      theme: ThemeData(
        colorScheme: .fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      home: HomeScreen(controller: controller),
    );
  }
}
