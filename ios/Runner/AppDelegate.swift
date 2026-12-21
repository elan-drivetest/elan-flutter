import UIKit
import Flutter
import GoogleMaps
import flutter_foreground_task

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GMSServices.provideAPIKey("AIzaSyDnd9VFp13_4PHat9CfdYIjtuyuJJOZ754")
    GeneratedPluginRegistrant.register(with: self)

    // The ride tracker (lib/data/trace/location_service_handler.dart) runs in
    // flutter_foreground_task's headless engine. Without this callback the
    // plugin refuses to start that engine on iOS, so no location is recorded.
    SwiftFlutterForegroundTaskPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
