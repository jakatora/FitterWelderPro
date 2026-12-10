import Flutter
import UIKit
import XCTest

final class RunnerTests: XCTestCase {
  @MainActor
  func testColdLaunchDisplaysFlutter() async throws {
    let deadline = Date().addingTimeInterval(45)
    while Date() < deadline {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      for scene in scenes where scene.activationState == .foregroundActive {
        if let window = scene.windows.first(where: { $0.isKeyWindow }),
           let controller = window.rootViewController as? FlutterViewController,
           controller.isDisplayingFlutterUI {
          let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
          screenshot.name = "FitterWelder cold launch"
          screenshot.lifetime = .keepAlways
          add(screenshot)
          return
        }
      }
      try await Task.sleep(nanoseconds: 200_000_000)
    }
    XCTFail("No Flutter frame appeared in the foreground scene after cold launch")
  }
}
