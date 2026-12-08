import Foundation

@main
struct RouteGuidanceSubscriptionSmoke {
    static func main() {
        let manager = RouteGuidanceManager()
        var sent: [UInt16] = []
        let send: (IAP2Message) throws -> Void = { sent.append($0.id) }
        let log: (String) -> Void = { _ in }
        let update = IAP2Message(id: RouteGuidanceMessages.routeID, parameters: [
            IAP2Parameter(id: 0, value: Data([0, 4])), IAP2Parameter(id: 1, value: Data([1]))
        ])

        manager.setRequested(true, send: send, log: log)
        manager.requestUpdates(send: send, log: log)
        precondition(sent.isEmpty)
        manager.setConnected()
        manager.requestUpdates(send: send, log: log)
        precondition(sent == [RouteGuidanceMessages.startID])
        manager.receive(update, log: log)
        precondition(manager.hasUpdate && manager.snapshot.state == 1)

        manager.setRequested(true, send: send, log: log)
        manager.requestUpdates(send: send, log: log)
        precondition(sent.count == 1 && manager.hasUpdate)
        manager.setRequested(false, send: send, log: log)
        manager.receive(update, log: log)
        precondition(sent == [RouteGuidanceMessages.startID, RouteGuidanceMessages.stopID])
        precondition(!manager.hasUpdate && manager.connected)

        manager.setRequested(true, send: send, log: log)
        manager.requestUpdates(send: send, log: log)
        manager.endSession(send: send, log: log)
        precondition(sent.suffix(2).elementsEqual([RouteGuidanceMessages.startID, RouteGuidanceMessages.stopID]))
        precondition(!manager.connected && manager.requested)
        manager.setConnected()
        manager.requestUpdates(send: send, log: log)
        precondition(sent.last == RouteGuidanceMessages.startID)
        print("PASS: navigation subscription follows projection and CarPlay reconnects")
    }
}
