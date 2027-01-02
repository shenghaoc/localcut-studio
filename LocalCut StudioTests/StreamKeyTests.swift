import Foundation
import Security
import Synchronization
import Testing
@testable import LocalCut_Studio

/// Settings that leave the user's own alone. Each test function has its own.
func temporaryDefaults(_ name: String = #function) -> UserDefaults {
    let suite = "LocalCutStudioTests.\(name)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

extension StreamKeyStore {
    /// A keychain that refuses everything.
    nonisolated static let refusing = StreamKeyStore(
        load: { _ in throw Failure(status: errSecUserCanceled) },
        save: { _, _ in throw Failure(status: errSecMissingEntitlement) },
        remove: { _ in throw Failure(status: errSecAuthFailed) })
}

private nonisolated final class MemoryKeys: Sendable {
    let keys: Mutex<[PublishEndpointType: String]>
    let reads = Mutex(0)
    /// Holds a read back, as a password prompt does.
    let prompt = DispatchSemaphore(value: 0)

    init(_ keys: [PublishEndpointType: String] = [:]) { self.keys = Mutex(keys) }

    func store(asks: Bool = false) -> StreamKeyStore {
        StreamKeyStore(
            load: { type in
                self.reads.withLock { $0 += 1 }
                if asks { self.prompt.wait() }
                return self.keys.withLock { $0[type] }
            },
            save: { key, type in self.keys.withLock { $0[type] = key } },
            remove: { type in self.keys.withLock { $0[type] = nil } })
    }
}

@Suite("Stream key", .timeLimit(.minutes(1)))
@MainActor
struct StreamKeyTests {
    private func makeModel(_ keys: StreamKeyStore, remembers: Bool, name: String = #function) -> EditorModel {
        let model = EditorModel()
        let settings = PublishSettings(defaults: temporaryDefaults(name), keys: keys)
        settings.setRemembersKey(remembers, for: .twitch)
        model.publishing.settings = settings
        return model
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition(), "Timed out")
    }

    @Test("The login keychain keeps one key for each service")
    func keychain() throws {
        // An entry of its own, made by this process, so macOS does not ask.
        let store = StreamKeyStore.keychain(service: "com.localcut.test.\(UUID().uuidString)")
        defer {
            try? store.remove(.twitch)
            try? store.remove(.cloudflare)
        }
        #expect(try store.load(.twitch) == nil)
        try store.save("made-up-1", .twitch)
        try store.save("made-up-2", .twitch)
        try store.save("made-up-3", .cloudflare)
        #expect(try store.load(.twitch) == "made-up-2")

        try store.remove(.twitch)
        try store.remove(.twitch)
        #expect(try store.load(.twitch) == nil)
        #expect(try store.load(.cloudflare) == "made-up-3")
    }

    @Test("A saved key is read when the panel opens, not before")
    func readsLate() async throws {
        let keys = MemoryKeys([.twitch: "made-up"])
        let model = makeModel(keys.store(), remembers: true)
        let panel = model.publishPanel
        #expect(keys.reads.withLock { $0 } == 0)

        panel.loadSettings(from: model)
        try await waitUntil { panel.bearerToken == "made-up" }
        #expect(panel.rememberToken)
        #expect(keys.reads.withLock { $0 } == 1)
    }

    @Test("Nothing is read unless the user chose to remember the key")
    func readsOnlyIfRemembered() async throws {
        let keys = MemoryKeys([.twitch: "made-up"])
        let model = makeModel(keys.store(), remembers: false)
        model.publishPanel.loadSettings(from: model)
        try await Task.sleep(for: .milliseconds(100))
        #expect(keys.reads.withLock { $0 } == 0)
        #expect(model.publishPanel.bearerToken.isEmpty)
    }

    @Test("A key typed while macOS asks for the password stays")
    func typedKeyWins() async throws {
        let keys = MemoryKeys([.twitch: "old"])
        let model = makeModel(keys.store(asks: true), remembers: true)
        let panel = model.publishPanel
        panel.loadSettings(from: model)
        try await waitUntil { keys.reads.withLock { $0 } == 1 }
        panel.bearerToken = "typed"
        keys.prompt.signal()
        // The queue runs in order, so the read is over after this.
        try await model.publishing.settings.removeKey(for: .cloudflare)
        try await Task.sleep(for: .milliseconds(50))
        #expect(panel.bearerToken == "typed")
    }

    @Test("Turning it on saves the key, and turning it off removes only that one")
    func remembers() async throws {
        let keys = MemoryKeys([.cloudflare: "other"])
        let model = makeModel(keys.store(), remembers: false)
        let panel = model.publishPanel
        panel.loadSettings(from: model)
        panel.bearerToken = "made-up"

        panel.setRemembersKey(true, model: model)
        try await waitUntil { keys.keys.withLock { $0[.twitch] } == "made-up" }
        #expect(model.publishing.settings.remembersKey(for: .twitch))

        panel.setRemembersKey(false, model: model)
        try await waitUntil { keys.keys.withLock { $0[.twitch] } == nil }
        #expect(!model.publishing.settings.remembersKey(for: .twitch))
        #expect(keys.keys.withLock { $0 } == [.cloudflare: "other"])
        #expect(panel.bearerToken == "made-up")
        #expect(panel.keyMessage.isEmpty)
    }

    @Test("A refused read, save and removal each tell the user, and the key stays usable")
    func refusals() async throws {
        let model = makeModel(.refusing, remembers: true)
        let panel = model.publishPanel
        panel.loadSettings(from: model)
        try await waitUntil { panel.keyMessage.contains("Type it here") }
        #expect(panel.rememberToken)

        panel.bearerToken = "typed"
        panel.setRemembersKey(true, model: model)
        try await waitUntil { panel.keyMessage.contains("Could not save") }
        #expect(!panel.rememberToken)
        #expect(!model.publishing.settings.remembersKey(for: .twitch))
        #expect(panel.bearerToken == "typed")

        panel.setRemembersKey(false, model: model)
        try await waitUntil { panel.keyMessage.contains("still in your keychain") }
    }
}
