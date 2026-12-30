import 'package:material_ui/material_ui.dart';

import 'core/cache/cache_store.dart';
import 'core/network/host_discovery.dart';
import 'ui/screens/hosts_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final cache = await CacheStore.open();
  runApp(RemotePlusApp(cache: cache));
}

class RemotePlusApp extends StatelessWidget {
  const RemotePlusApp({super.key, required this.cache, this.discoveryFactory});

  final CacheStore cache;
  final HostDiscovery Function()? discoveryFactory;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PresenterRemote+',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepOrange, brightness: Brightness.dark),
      ),
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepOrange),
      ),
      home: HostsScreen(cache: cache, discoveryFactory: discoveryFactory),
    );
  }
}
