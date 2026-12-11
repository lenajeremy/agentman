import AppKit
import SwiftUI
import XCTest
@testable import Agentman

/// Settings › Your phone › Relay server: what the daemon says read right,
/// the words for each relay, and pictures of the row and the form, which run
/// with TEST_RUNNER_AGENTMAN_SHOTS=<folder> set.
@MainActor
final class RelaySettingsTests: XCTestCase {
    private static let agentmans = RelayInfo(url: "https://agentman-production.up.railway.app", isDefault: true)
    private static let own = RelayInfo(url: "https://relay.mycompany.dev")

    func testTheDaemonsAnswerIsRead() throws {
        let event = try JSONDecoder().decode(DaemonEvent.self, from: Data("""
        {"type":"relay","relay":{"url":"https://agentman-production.up.railway.app","default":true}}
        """.utf8))
        XCTAssertEqual(event.relay?.isDefault, true)
        XCTAssertEqual(event.relay?.host, "agentman-production.up.railway.app")
        XCTAssertEqual(event.relay?.isOwn, false)
        let checked = try JSONDecoder().decode(DaemonEvent.self, from: Data("""
        {"type":"relay","relay":{"url":"https://relay.mycompany.dev","ok":true,"version":"0.51.1"}}
        """.utf8))
        XCTAssertEqual(checked.relay?.isOwn, true)
        XCTAssertEqual(checked.relay?.version, "0.51.1")
        var request = DaemonRequest(.setRelay)
        request.relayUrl = "relay.mycompany.dev"
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "set_relay")
        XCTAssertEqual(json["relayUrl"] as? String, "relay.mycompany.dev")
    }

    func testEachRelayIsSaidPlainly() {
        XCTAssertTrue(RelayCard.detail(Self.agentmans).hasPrefix("Agentman's relay."))
        XCTAssertTrue(RelayCard.detail(Self.own).hasPrefix("relay.mycompany.dev, your own."))
        XCTAssertEqual(RelayCard.detail(RelayInfo(url: "https://env.example.com", fixedBy: "AGENTMAN_RELAY")),
                       "env.example.com, set by AGENTMAN_RELAY. Change it there.")
        XCTAssertEqual(RelayInfo(url: "HTTPS://Relay.MyCompany.Dev").host, "Relay.MyCompany.Dev")
        XCTAssertTrue(RelayCard.detail(RelayInfo(url: "", off: true)).hasPrefix("Off"))
        XCTAssertEqual(RelayCard.detail(RelayInfo(url: "", fixedBy: "the -relay flag", off: true)),
                       "Off, set by the -relay flag. This Mac runs without a relay, so your phones can't reach it.")

        var answered = Self.own
        answered.ok = true
        answered.version = "0.51.1"
        XCTAssertEqual(RelayCard.answer(answered, current: Self.agentmans), "It answers. Agentman relay 0.51.1.")
        XCTAssertEqual(RelayCard.answer(answered, current: Self.own), "It answers. It's the relay this Mac uses now.")
        answered.version = nil
        XCTAssertEqual(RelayCard.answer(answered, current: Self.agentmans), "It answers as an Agentman relay.")
        for built in ["dev", "b58ebd184a72d9821b57379936a31e759416472b"] {
            answered.version = built
            XCTAssertEqual(RelayCard.answer(answered, current: Self.agentmans), "It answers as an Agentman relay.", built)
        }
        answered.version = "v0.52.0"
        XCTAssertEqual(RelayCard.answer(answered, current: Self.agentmans), "It answers. Agentman relay 0.52.0.")

        XCTAssertEqual(RelayCard.warning(phones: 0), "Typing the code only works with Agentman's relay; with your own, scan it.")
        XCTAssertTrue(RelayCard.warning(phones: 1).hasPrefix("Your phone will lose this Mac until it scans"))
        XCTAssertTrue(RelayCard.warning(phones: 2).hasPrefix("Your 2 phones will lose this Mac until they scan"))
        XCTAssertTrue(RelayCard.goingBack(phones: 0).contains("Agentman's relay"))
        XCTAssertTrue(RelayCard.goingBack(phones: 1).hasPrefix("Your phone will lose this Mac until it pairs again"))
        XCTAssertTrue(RelayCard.goingBack(phones: 2).hasPrefix("Your 2 phones will lose this Mac until they pair again"))
    }

    // MARK: Pictures

    func testRenderRelay() throws {
        guard let out = ProcessInfo.processInfo.environment["AGENTMAN_SHOTS"] else { throw XCTSkip("for screenshots") }
        let folder = URL(fileURLWithPath: out)
        var answered = Self.own
        answered.ok = true
        answered.version = "0.51.1"
        let refused = RelayInfo(url: "https://example.com", error: "It answers, but not as an Agentman relay.")
        let longError = RelayInfo(url: "http://relay.mycompany.dev",
                                  error: "Plaintext relay transport is allowed only on loopback; use HTTPS for relay.mycompany.dev.")
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            for (name, relay, card) in [
                ("agentmans", Self.agentmans, RelayCard()),
                ("own", Self.own, RelayCard()),
                ("fixed", RelayInfo(url: "https://env.example.com", fixedBy: "AGENTMAN_RELAY"), RelayCard()),
                ("form", Self.agentmans, RelayCard(editing: "https://relay.mycompany.dev", checked: answered)),
                ("form-change", Self.own, RelayCard(editing: "https://relay.mycompany.dev", checked: answered)),
                ("form-refused", Self.agentmans, RelayCard(editing: "https://example.com", checked: refused)),
                ("form-long-error", Self.agentmans, RelayCard(editing: "http://relay.mycompany.dev", checked: longError)),
                ("form-empty", Self.agentmans, RelayCard(editing: "", problem: nil)),
            ] {
                let store = try store()
                store.relay = relay
                try render(DevicesSettings(pairing: name == "own" ? PairingPanel(showing: DevicesTests.code) : nil, relay: card),
                           size: CGSize(width: 640, height: name == "own" ? 820 : 720), dark: dark, store: store,
                           to: folder.appendingPathComponent("relay-\(name)-\(look).png"))
            }
        }
    }

    private func store() throws -> AgentsStore {
        let store = AgentsStore(client: DaemonClient(socketPath: "/nonexistent/agentman-relay.sock"))
        store.apply(try JSONDecoder().decode(DaemonEvent.self, from: Data(DevicesTests.devices.utf8)))
        return store
    }

    private func render<V: View>(_ view: V, size: CGSize, dark: Bool, store: AgentsStore, to url: URL) throws {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = NSHostingView(rootView: view.environment(store).frame(width: size.width, height: size.height, alignment: .top)
            .background(Palette.paper))
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let content = try XCTUnwrap(window.contentView)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        window.close()
    }
}
