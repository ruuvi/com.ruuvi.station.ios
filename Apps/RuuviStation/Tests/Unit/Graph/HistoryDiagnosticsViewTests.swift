#if DEBUG || ALPHA
@testable import station
@testable import RuuviCloud
import UIKit
import XCTest

@MainActor
final class HistoryDiagnosticsViewTests: XCTestCase {
    func testReportScreenRefreshesClearsAndOpensShareSheet() async throws {
        let diagnostics = CloudHistoryDiagnostics()
        diagnostics.setEnabled(true)
        let query = try CloudGraphQuery(sensors: ["AA:BB:CC:DD:EE:FF"], since: 100, until: 200)
        diagnostics.graph(.openedCustom, query: query)
        try recordServerFailure(in: diagnostics)
        let controller = HistoryDiagnosticsViewController(diagnostics: diagnostics)
        let navigation = UINavigationController(rootViewController: controller)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.loadViewIfNeeded()
        navigation.view.layoutIfNeeded()
        XCTAssertEqual(controller.title, "History Diagnostics")
        let report = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? UITextView }.first)
        XCTAssertTrue(report.text.contains("Ruuvi Station"))
        XCTAssertTrue(report.text.contains("calendar="))
        XCTAssertTrue(report.text.contains("graph=openedCustom Sensor 1"))
        XCTAssertFalse(report.text.contains("AA:BB:CC:DD:EE:FF"))
        diagnostics.graph(.detail, query: query)
        let refresh = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.last)
        UIApplication.shared.sendAction(try XCTUnwrap(refresh.action), to: refresh.target, from: refresh, for: nil)
        XCTAssertTrue(report.text.contains("graph=detail"))
        attach(navigation.view, name: "History Diagnostics — synthetic report")
        let previousFiles = reportFiles()
        let share = try XCTUnwrap(controller.navigationItem.rightBarButtonItems?.first)
        UIApplication.shared.sendAction(try XCTUnwrap(share.action), to: share.target, from: share, for: nil)
        for _ in 0..<50 {
            if controller.presentedViewController != nil || navigation.presentedViewController != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let activity = controller.presentedViewController ?? navigation.presentedViewController
        XCTAssertTrue(activity is UIActivityViewController,
                      "Presented: \(String(describing: activity.map { type(of: $0) })); "
                      + "scene: \(scene.activationState.rawValue)")
        attach(window, name: "History Diagnostics — share sheet")
        let export = try verifyExport(report.text, files: reportFiles().subtracting(previousFiles))
        (activity as? UIActivityViewController)?.completionWithItemsHandler?(nil, false, nil, nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.path))
        navigation.dismiss(animated: false)
        let clear = try XCTUnwrap(controller.navigationItem.leftBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(clear.action), to: clear.target, from: clear, for: nil)
        XCTAssertFalse(report.text.contains("graph=openedCustom"))
        XCTAssertFalse(report.text.contains("graph=detail"))
        XCTAssertTrue(diagnostics.isEnabled, "Clear must keep recording for the next reproduction")
    }

    private func verifyExport(_ displayed: String, files: Set<URL>) throws -> URL {
        XCTAssertEqual(files.count, 1)
        let url = try XCTUnwrap(files.first)
        let exported = try String(contentsOf: url, encoding: .utf8)
        XCTAssertEqual(exported, displayed, "Share must export the refreshed on-screen report")
        XCTAssertTrue(exported.contains("http=400"))
        XCTAssertTrue(exported.contains("error=`since` is after `until` or in the future."))
        return url
    }

    private func recordServerFailure(in diagnostics: CloudHistoryDiagnostics) throws {
        let query = try CloudHistoryPageQuery(sensor: "AA:BB:CC:DD:EE:FF", since: 100, until: 200, mode: .dense)
        let url = try XCTUnwrap(URL(string: "https://testnet.ruuvi.com/get"))
        let request = diagnostics.begin(query, wire: query, baseURL: url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
        let body = Data(#"{"code":"ER_INVALID_ARGUMENT","error":"`since` is after `until` or in the future."}"#.utf8)
        diagnostics.finish(request, response: response, errorBody: body,
                           result: .failure(CloudGraphError.http(status: 400, retryAfter: nil)))
    }

    private func reportFiles() -> Set<URL> {
        let directories = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                       includingPropertiesForKeys: nil)) ?? []
        return Set(directories.map { $0.appendingPathComponent("ruuvi-history-diagnostics.txt") }
            .filter { FileManager.default.fileExists(atPath: $0.path) })
    }

    private func attach(_ view: UIView, name: String) {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
