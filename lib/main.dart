import 'package:tachyon/app/app_bootstrap.dart';

/// Application entry point forwarding CLI arguments to [AppBootstrap].
Future<void> main([List<String> args = const []]) => AppBootstrap.run(args);
