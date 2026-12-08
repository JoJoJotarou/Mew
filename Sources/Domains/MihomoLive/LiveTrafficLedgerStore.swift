import Foundation
import Mihomo

/// Persists one atomic JSON file per local calendar day under `<root>/Ledger/YYYY-MM-DD.json`.
public struct LiveTrafficLedgerStore: TrafficLedgerStore {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var ledgerDirectory: URL {
        root.appending(path: "Ledger", directoryHint: .isDirectory)
    }

    private func fileURL(for day: LocalDay) -> URL {
        ledgerDirectory.appending(path: "\(day.dateString).json")
    }

    public func loadDay(_ day: LocalDay) throws(TrafficLedgerError) -> DailyTrafficLedger? {
        let file = fileURL(for: day)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw .unreadable(path: file.path, problem: error.localizedDescription)
        }

        let decoded: DailyTrafficLedger
        do {
            decoded = try JSONDecoder().decode(DailyTrafficLedger.self, from: data)
        } catch {
            throw .corrupt(path: file.path, problem: String(describing: error))
        }

        guard decoded.day == day else {
            throw .corrupt(
                path: file.path,
                problem: "ledger day \(decoded.day.dateString) does not match \(day.dateString)"
            )
        }
        return decoded
    }

    public func saveDay(_ ledger: DailyTrafficLedger) throws(TrafficLedgerError) {
        let file = fileURL(for: ledger.day)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(ledger)
        } catch {
            throw .unwritable(path: file.path, problem: String(describing: error))
        }

        do {
            try FileManager.default.createDirectory(at: ledgerDirectory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            throw .unwritable(path: file.path, problem: error.localizedDescription)
        }
    }

    public func prune(keepingSince oldestDay: LocalDay) throws(TrafficLedgerError) {
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: ledgerDirectory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            throw .unreadable(path: ledgerDirectory.path, problem: error.localizedDescription)
        }

        for entry in entries {
            guard entry.pathExtension == "json",
                (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }

            let stem = entry.deletingPathExtension().lastPathComponent
            guard let day = LocalDay(dateString: stem), day < oldestDay else { continue }

            do {
                try FileManager.default.removeItem(at: entry)
            } catch CocoaError.fileNoSuchFile {
                continue
            } catch {
                throw .unwritable(path: entry.path, problem: error.localizedDescription)
            }
        }
    }
}
