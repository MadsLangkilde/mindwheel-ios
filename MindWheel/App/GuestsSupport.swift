import Foundation
import MindWheelCore
import UIKit

/// MindWheels announced on the local network as `_mindwheel._tcp`, resolved for their address and TXT record.
@MainActor
final class BonjourNearbyBrowser: NSObject, NearbyBrowser {
    private var browser: NetServiceBrowser?
    private var services: [String: NetService] = [:]
    private var found: [String: MindWheelLink] = [:]
    private var sink: (@MainActor ([MindWheelLink]) -> Void)?

    func start(_ found: @escaping @MainActor ([MindWheelLink]) -> Void) {
        sink = found
        let b = NetServiceBrowser()
        b.delegate = self
        browser = b
        b.searchForServices(ofType: "_mindwheel._tcp.", inDomain: "local.")
    }

    func stop() {
        browser?.stop()
        browser = nil
        services.values.forEach { $0.stop() }
        services = [:]
        found = [:]
        sink = nil
    }

    private func publish() { sink?(Array(found.values)) }

    fileprivate func add(_ s: NetService) {
        services[s.name] = s
        s.delegate = self
        s.resolve(withTimeout: 10)
        s.startMonitoring()
    }

    fileprivate func remove(_ s: NetService) {
        services[s.name]?.stop()
        services[s.name] = nil
        found[s.name] = nil
        publish()
    }

    fileprivate func resolved(_ s: NetService) {
        var txt: [String: String] = [:]
        if let data = s.txtRecordData() {
            for (k, v) in NetService.dictionary(fromTXTRecord: data) { txt[k] = String(data: v, encoding: .utf8) ?? "" }
        }
        let addresses = (s.addresses ?? []).compactMap(Self.numericHost)
        let host = addresses.first { !$0.contains(":") } ?? addresses.first
        guard let link = MindWheelLink.nearby(service: s.name, txt: txt, host: host, port: s.port > 0 ? s.port : nil) else { return }
        found[s.name] = link
        publish()
    }

    private static func numericHost(_ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return nil }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(data.count), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
            let s = String(cString: buf)
            return s.hasPrefix("fe80") ? nil : s
        }
    }
}

extension BonjourNearbyBrowser: NetServiceBrowserDelegate, NetServiceDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { add(service) }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        MainActor.assumeIsolated { remove(service) }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        MainActor.assumeIsolated { resolved(sender) }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        MainActor.assumeIsolated { resolved(sender) }
    }
}

@MainActor private var personKey: PersonKey?

extension AppModel {
    func makeGuests() -> Guests {
        Guests(store: GuestStore(secrets: KeychainStore(), plain: DefaultsStore()), browser: BonjourNearbyBrowser(),
               signer: { [weak self] in self?.personSigner() }, deviceName: { UIDevice.current.name },
               ownFingerprints: { [weak self] in Set(self?.connection.pairings.macs.map(\.fingerprint) ?? []) },
               ask: { [weak self] q in await self?.confirmations.ask(q) ?? false })
    }

    /// The phone's MindWheel identity for joining other people's MindWheels; nil where no key can be made.
    func personSigner() -> PersonSigner? {
        if personKey == nil { personKey = PersonKey.load(KeychainStore()) }
        guard let key = personKey else { return nil }
        let name = guests.store.personName.trimmingCharacters(in: .whitespaces)
        return key.signer(name: name.isEmpty ? deviceName : name, email: guests.store.personEmail)
    }

    /// The four words others see for the phone's key.
    var personWords: String? {
        if personKey == nil { personKey = PersonKey.load(KeychainStore()) }
        return personKey?.words
    }

    /// Reconnects to the MindWheels joined before, and tells the user when someone asks to join their Mac.
    func startGuests() {
        guests.resume()
        Task { [weak self] in
            guard let self else { return }
            for await (name, _) in self.events.stream() where name == "network.changed" { await self.joinRequestsChanged() }
        }
        Task { [weak self] in
            guard let self else { return }
            for await (name, data) in self.events.stream() where name == TaskRequests.changed && data.string("status") == "pending" {
                await self.taskRequested(data.text("id"))
            }
        }
    }

    /// Someone asked to add tasks to one of the user's factories: say so, with Open, when the phone may decide it.
    private func taskRequested(_ id: String?) async {
        guard let id, let o = try? await call("factory.requests", TaskRequests.listParams(pendingOnly: true)),
              let r = TaskRequest.list(o).first(where: { $0.id == id && $0.canDecide }) else { return }
        show(r.headline, action: "Open", route: .approvals())
    }

    private func joinRequestsChanged() async {
        guard let r = try? await call("network.get") else { return }
        let waiting = NetworkInfo.parse(r).requests.filter(\.waiting)
        guard let first = waiting.first else { return }
        let who = first.name.isEmpty ? "Someone" : first.name
        let more = waiting.count > 1 ? " (and \(waiting.count - 1) more)" : ""
        show("\(who) wants to join \(connection.pairedMacName ?? "your Mac")\(more)", action: "Open", route: .network)
    }

    /// The app came to the front: look on Wi-Fi (Bonjour) for MindWheels.
    func guestsShown() { guests.startBrowsing() }

    func guestsHidden() { guests.stopBrowsing() }

    /// Asks the Mac for the MindWheels it finds on its network and tailnet; an older Mac without it is left alone.
    func lookForMindWheelsViaMac(refresh: Bool = false) async {
        guard connection.state.isConnected,
              let r = try? await connection.rpc.call("network.nearby", jsonOf(("refresh", refresh ? true : nil)), timeout: 30) else { return }
        guests.foundByMac(r.objects("mindwheels").compactMap(MindWheelLink.fromNearby))
    }
}
