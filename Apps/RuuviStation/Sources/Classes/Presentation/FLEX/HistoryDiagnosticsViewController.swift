#if DEBUG || ALPHA
import RuuviCloud
import RuuviLocal
import UIKit

/// QA-only; export exactly the redacted report displayed here.
final class HistoryDiagnosticsViewController: UIViewController {
    private let textView = UITextView()
    private let diagnostics: CloudHistoryDiagnostics
    private var exportURL: URL?

    init(diagnostics: CloudHistoryDiagnostics = .shared) {
        self.diagnostics = diagnostics
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder _:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "History Diagnostics"
        view.backgroundColor = .systemBackground
        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.accessibilityIdentifier = "history-diagnostics-report"
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(barButtonSystemItem: .action, target: self, action: #selector(share)),
            UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(refresh)),
        ]
        navigationItem.leftItemsSupplementBackButton = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Clear", style: .plain,
                                                          target: self, action: #selector(clear))
        refresh()
    }

    private func report() -> String {
        #if ALPHA
        let configuration = "Alpha"
        #else
        let configuration = "Debug"
        #endif
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let flags = RuuviLocalFactoryUserDefaults().createLocalFlags()
        let settings = RuuviLocalFactoryUserDefaults().createLocalSettings()
        return "Ruuvi Station \(version) (\(build)) — \(configuration)\n"
            + "Device: \(UIDevice.current.model) (\(Self.hardware)); iOS \(UIDevice.current.systemVersion)\n"
            + "Enable longer history: \(flags.cloudHistoryAggregation)"
            + "; duration_hours: \(settings.chartDurationHours); all: \(settings.chartShowAll)\n\n"
            + diagnostics.text()
    }

    private static var hardware: String {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? "simulator"
        #else
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        #endif
    }

    @objc private func refresh() {
        textView.text = report()
    }

    @objc private func clear() {
        diagnostics.clear()
        removeExport()
        refresh()
    }

    @objc private func share() {
        refresh()
        removeExport()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("ruuvi-history-diagnostics.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try textView.text.write(to: url, atomically: true, encoding: .utf8)
            exportURL = url
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            activity.popoverPresentationController?.barButtonItem = navigationItem.rightBarButtonItems?.first
            activity.completionWithItemsHandler = { [weak self] _, _, _, _ in self?.removeExport() }
            present(activity, animated: true)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            let alert = UIAlertController(title: "History Diagnostics", message: "Could not prepare the report.",
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }
    }

    private func removeExport() {
        if let exportURL { try? FileManager.default.removeItem(at: exportURL.deletingLastPathComponent()) }
        exportURL = nil
    }

    deinit { removeExport() }
}
#endif
