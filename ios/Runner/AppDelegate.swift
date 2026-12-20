import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "lm_mini_chat/video_thumbnail",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard call.method == "thumbnail" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
        let path = args["path"] as? String,
        !path.isEmpty
      else {
        result(FlutterError(code: "bad_args", message: "Missing video path", details: nil))
        return
      }
      let maxWidth = args["maxWidth"] as? Int ?? 1024
      DispatchQueue.global(qos: .userInitiated).async {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        let time = CMTime(seconds: 0, preferredTimescale: 600)
        do {
          let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
          let image = UIImage(cgImage: cgImage)
          guard let data = image.jpegData(compressionQuality: 0.8) else {
            DispatchQueue.main.async {
              result(FlutterError(code: "thumbnail_failed", message: "JPEG encode failed", details: nil))
            }
            return
          }
          DispatchQueue.main.async {
            result(FlutterStandardTypedData(bytes: data))
          }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(code: "thumbnail_failed", message: error.localizedDescription, details: nil))
          }
        }
      }
    }
  }
}
