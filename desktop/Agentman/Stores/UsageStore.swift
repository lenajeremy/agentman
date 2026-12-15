import Foundation

private struct UsageUICache: Codable {
    var usage: [String: Usage]
    var limits: Limits?
}

extension AgentsStore {
    /// What the agents spent over the last days days (1, 7, 30, 90, 180, 365
    /// or 0 for all time), as the daemon sums it from their own records.
    func usage(days: Int) async throws -> Usage {
        var request = DaemonRequest(.usage)
        request.days = days
        let reply = try await client.request(request, timeout: 120)
        if reply.type == "error" {
            let message = reply.error ?? ""
            if message.contains("unsupported request") {
                throw WorkspaceError(message: "Update Agentman to see usage.")
            }
            throw WorkspaceError(message: message.replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression))
        }
        guard let usage = reply.usage else { throw WorkspaceError(message: "Couldn't load usage data from the daemon.") }
        cachedUsage[days] = usage
        scheduleUsageAndLimitsCacheSave()
        return usage
    }

    private static var usageCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Agentman", isDirectory: true)
            .appendingPathComponent("usage-ui-cache.json")
    }

    func loadUsageAndLimitsCache() {
        guard persistUsageCache, let url = Self.usageCacheURL,
              let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(UsageUICache.self, from: data)
        else { return }
        if cachedUsage.isEmpty {
            var restored: [Int: Usage] = [:]
            for (key, value) in cache.usage {
                if let days = Int(key) { restored[days] = value }
            }
            cachedUsage = restored
        }
        if cachedLimits == nil {
            cachedLimits = cache.limits
        }
    }

    func scheduleUsageAndLimitsCacheSave() {
        guard persistUsageCache, let url = Self.usageCacheURL else { return }
        let snapshot = UsageUICache(
            usage: Dictionary(uniqueKeysWithValues: cachedUsage.map { (String($0.key), $0.value) }),
            limits: cachedLimits
        )
        usageCacheWrite?.cancel()
        usageCacheWrite = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
