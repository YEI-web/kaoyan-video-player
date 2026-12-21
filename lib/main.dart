import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import 'audio_handler.dart';
import 'home_page.dart';
import 'media_server.dart';
import 'store.dart';

late final KaoyanAudioHandler audioHandler;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppStore.instance.load();
  await MediaHub.instance.ensureStarted();
  audioHandler = await AudioService.init(
    builder: KaoyanAudioHandler.new,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.yei.kaoyan_player.channel.audio',
      androidNotificationChannelName: '课程音频播放',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
      androidNotificationIcon: 'mipmap/ic_launcher',
    ),
  );
  runApp(const KaoyanApp());
}

class KaoyanApp extends StatelessWidget {
  const KaoyanApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF4C6FFF),
      brightness: Brightness.dark,
    );
    return MaterialApp(
      title: '视频播放器',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: scheme,
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF0F1116),
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          backgroundColor: Color(0xFF0F1116),
          elevation: 0,
        ),
      ),
      home: const HomePage(),
    );
  }
}
