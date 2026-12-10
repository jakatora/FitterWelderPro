import Flutter
import UIKit
import PDFKit
import Vision
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // flutter_local_notifications (przypomnienia o uprawnieniach spawacza):
    // delegat centrum powiadomień, żeby przypomnienie pokazało się także przy
    // otwartej aplikacji (README wtyczki, „iOS setup"). O zgodę na
    // powiadomienia aplikacja pyta dopiero przy włączeniu przypomnień.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let registry = engineBridge.pluginRegistry
    GeneratedPluginRegistrant.register(with: registry)
    if let registrar = registry.registrar(forPlugin: "FitterPidPdf") {
      FlutterMethodChannel(name: "fitterwelder/pid_pdf", binaryMessenger: registrar.messenger())
        .setMethodCallHandler { call, reply in
          guard call.method == "render" else { reply(FlutterMethodNotImplemented); return }
          guard let args = call.arguments as? [String: Any],
                let source = args["source"] as? String, let target = args["target"] as? String,
                let index = args["page"] as? Int, let edge = args["edge"] as? Int,
                (1...3400).contains(edge) else {
            reply(FlutterError(code: "pdf", message: "Invalid PDF page request", details: nil))
            return
          }
          DispatchQueue.global(qos: .userInitiated).async {
            do {
              guard let pdf = PDFDocument(url: URL(fileURLWithPath: source)), !pdf.isLocked,
                    index >= 0, index < pdf.pageCount,
                    let page = pdf.page(at: index),
                    let quartzPage = page.pageRef else { throw CocoaError(.fileReadCorruptFile) }
              let bounds = quartzPage.getBoxRect(.cropBox).standardized
              let rotated = abs(page.rotation % 180) == 90
              let w = rotated ? bounds.height : bounds.width
              let h = rotated ? bounds.width : bounds.height
              guard w > 0, h > 0 else { throw CocoaError(.fileReadCorruptFile) }
              let scale = CGFloat(edge) / max(w,h)
              let size = CGSize(width: max(1,(w*scale).rounded()), height: max(1,(h*scale).rounded()))
              let format = UIGraphicsImageRendererFormat()
              format.scale = 1
              format.opaque = true
              let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
                let canvas = renderer.cgContext
                let area = CGRect(origin: .zero, size: size)
                canvas.setFillColor(UIColor.white.cgColor)
                canvas.fill(area)
                canvas.translateBy(x: 0, y: size.height)
                canvas.scaleBy(x: 1, y: -1)
                canvas.concatenate(quartzPage.getDrawingTransform(.cropBox, rect: area, rotate: 0, preserveAspectRatio: true))
                canvas.drawPDFPage(quartzPage)
              }
              guard let png = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
              try png.write(to: URL(fileURLWithPath: target))
              let count = pdf.pageCount
              DispatchQueue.main.async { reply(count) }
            } catch {
              DispatchQueue.main.async { reply(FlutterError(code: "pdf", message: error.localizedDescription, details: nil)) }
            }
          }
        }
    }
    if let registrar = registry.registrar(forPlugin: "FitterPidOcr") {
      FlutterMethodChannel(name: "fitterwelder/pid_ocr", binaryMessenger: registrar.messenger()).setMethodCallHandler { call, reply in
        guard call.method == "read", let bytes = call.arguments as? FlutterStandardTypedData,
              let image = UIImage(data: bytes.data)?.cgImage else { reply(FlutterMethodNotImplemented); return }
        DispatchQueue.global(qos: .userInitiated).async {
          var best = -1
          var answer: [String: Any] = [:]
          do {
            for (q, orientation) in [(0,CGImagePropertyOrientation.up),(3,.left),(1,.right),(2,.down)] {
              let request = VNRecognizeTextRequest()
              request.recognitionLevel = .accurate
              request.usesLanguageCorrection = false
              try VNImageRequestHandler(cgImage: image, orientation: orientation).perform([request])
              let w = CGFloat(q % 2 == 0 ? image.width : image.height)
              let h = CGFloat(q % 2 == 0 ? image.height : image.width)
              var notes: [[String: Any]] = []
              var score = 0
              for observation in request.results ?? [] {
                guard let text = observation.topCandidates(1).first?.string else { continue }
                let b = observation.boundingBox
                notes.append(["text":text,"box":[b.minX*w,(1-b.maxY)*h,b.maxX*w,(1-b.minY)*h]])
                score += text.range(of:"DN *[0-9]|[A-Z]+[0-9]+-",options:.regularExpression) != nil ? 5 : (text.count>2 ? 1 : 0)
              }
              if score > best { best=score;answer=["turns":q,"notes":notes] }
            }
            DispatchQueue.main.async { reply(answer) }
          } catch { DispatchQueue.main.async { reply(FlutterError(code:"OCR",message:error.localizedDescription,details:nil)) } }
        }
      }
    }
  }
}
