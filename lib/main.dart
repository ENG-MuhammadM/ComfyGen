import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

import 'app_controller.dart';
import 'ui/home_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final controller = AppController();
  await controller.load();
  runApp(ComfyGenApp(controller: controller));
}

class ComfyGenApp extends StatelessWidget {
  const ComfyGenApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF6750A4);
    return MaterialApp(
      title: 'ComfyGen',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: seed)),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark),
      ),
      home: HomeScreen(controller: controller),
    );
  }
}
