import 'package:material_ui/material_ui.dart';

import 'core/theme/app_theme.dart';
import 'features/ar_tryon/ar_tryon_screen.dart';

class MehndiArApp extends StatelessWidget {
  const MehndiArApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mehndi AR',
      debugShowCheckedModeBanner: false,
      theme: MehndiTheme.darkTheme(),
      home: const ArTryOnScreen(),
    );
  }
}
