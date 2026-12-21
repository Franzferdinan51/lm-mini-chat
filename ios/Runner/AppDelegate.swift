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
      guard call.method == "frames" || call.method == "thumbnail" else {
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
      let maxFrames = args["maxFrames"] as? Int ?? 8
      let maxWidth = args["maxWidth"] as? Int ?? 768
      DispatchQueue.global(qos: .userInitiated).async {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
        let duration = CMTimeGetSeconds(asset.duration)
        let count = max(1, min(call.method == "thumbnail" ? 1 : maxFrames, 32))
        var frames: [FlutterStandardTypedData] = []
        for index in 0..<count {
          let fraction = count <= 1 ? 0.0 : Double(index) / Double(count - 1)
          let rawSeconds = duration.isFinite && duration > 0 ? duration * fraction : 0
          let seconds = max(0, min(rawSeconds, max(duration - 0.05, 0)))
          let time = CMTime(seconds: seconds, preferredTimescale: 600)
          do {
            let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
            let image = UIImage(cgImage: cgImage)
            if let data = image.jpegData(compressionQuality: 0.8), !data.isEmpty {
              frames.append(FlutterStandardTypedData(bytes: data))
            }
          } catch {
            continue
          }
        }
        DispatchQueue.main.async {
          if frames.isEmpty {
            result(FlutterError(code: "no_frame", message: "No video frames found", details: nil))
          } else {
            result(frames)
          }
        }
      }
    }
  }
}
