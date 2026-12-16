import 'package:flutter/material.dart';
import 'package:fluttersmartapp/Screens/smart_geo_assist_page.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:fluttersmartapp/Screens/login.page.dart';
import 'package:fluttersmartapp/Screens/register.page.dart';
import 'Screens/home.page.dart';
import 'Screens/ai_chat.page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: 'https://jllmircmksnimmcddezt.supabase.co',
    publishableKey: 'sb_publishable_fMXg0bIJ4PT7otdOtaY9OA_jUbGMGJp',
  );
  runApp(MyApp());
}
class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      initialRoute: Supabase.instance.client.auth.currentSession != null
          ? '/home'
          : '/register',
      routes: {
        '/login' : (context)=>LoginPage(),
        '/home' : (context)=>HomePage(),
        '/register' : (context)=>RegisterPage(),
        '/ai_chat' :(context)=>const AIChatPage(),
        '/smart-geo-assist' :(context)=> SmartGeoAssistPage(),

      },
    );
  }
}