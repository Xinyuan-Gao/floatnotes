import Foundation

enum AppRelaunch {
    static func afterTermination() {
        let app = Bundle.main.bundleURL
        guard app.pathExtension == "app" else { return }
        UserDefaults.standard.synchronize()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = """
        pid=$1
        shift
        for second in 0 1 2 3 4 5 6 7 8 9; do
            if ! kill -0 "$pid" 2>/dev/null; then exec /usr/bin/open "$@"; fi
            sleep 1
        done
        """
        let appEnvironment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("FLOATNOTES_") }
        let options = appEnvironment.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        process.arguments = ["-c", script, "floatnotes-relaunch", String(getpid()), "-n", app.path] + options
        do { try process.run() }
        catch { NSLog("[app] Language relaunch failed: %@", error.localizedDescription) }
    }
}
