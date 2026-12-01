import Foundation

enum ClaudeQuotaBridge {
    private struct Reading: Decodable {
        struct Window: Decodable {
            let usedPercentage: Double
            let resetsAt: Double?
        }
        let observed: Double
        let fiveHour: Window?
        let sevenDay: Window?
    }

    static func accounts(in directory: URL) -> [AgentQuotaAccount] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
        else { return [] }
        return enumerator.prefix(128).compactMap { item -> AgentQuotaAccount? in
            guard let url = item as? URL, url.pathExtension == "json" else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            guard
                name == "default" || name.range(of: #"^account-[1-9][0-9]{0,2}$"#, options: .regularExpression) != nil,
                let attrs = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                let handle = try? FileHandle(forReadingFrom: url)
            else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 4097), data.count <= 4096,
                let reading = try? decoder.decode(Reading.self, from: data)
            else { return nil }
            let windows: [AgentQuotaWindow] = [(300, reading.fiveHour), (10080, reading.sevenDay)].compactMap {
                minutes, raw in
                guard let raw, (0...100).contains(raw.usedPercentage) else { return nil }
                return .init(
                    bucket: "claude", minutes: minutes, remaining: 100 - raw.usedPercentage,
                    reset: raw.resetsAt.map(Date.init(timeIntervalSince1970:)),
                    observed: Date(timeIntervalSince1970: reading.observed))
            }
            return .init(id: name, identified: name != "default", windows: windows)
        }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}
