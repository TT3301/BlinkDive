import XCTest
@testable import BlinkDiveMobileCore

final class LiveNavigationTests: XCTestCase {
    func testIslandShowsRequestedDestinationBeforeReusingAnOpenPage() {
        let zh = Locale(identifier: "zh-CN")
        XCTAssertEqual(LiveNavigation(.about).progress(0, locale: zh), "打开关于本机")
        XCTAssertEqual(LiveNavigation(.serial).progress(0, locale: zh), "查找序列号")
        XCTAssertEqual(LiveNavigation(.settings, launch: .home).progress(0, locale: zh), "在主屏幕查找")
        XCTAssertEqual(LiveNavigation(.settings, launch: .spotlight).progress(0, locale: zh), "正在使用系统搜索")
    }

    func testNaturalRequestsAndShortFollowUps() throws {
        let cases: [(String, LiveNavigation.Destination)] = [
            ("帮我把设置打开", .settings), ("General", .general), ("About", .about),
            ("打开设置", .settings), ("滑到通用", .general), ("点开本机", .about),
            ("我要看一下序列号", .serial), ("请打开设置，然后滑到通用，点开本机，我要看一下序列号。", .serial),
            ("打开设置，点击通用，关于本机，查看型号名称", .model),
            ("Open Settings, then tap General, tap About, read my serial number.", .serial),
            ("查看系统版本", .version), ("打開設定，點開一般，點開關於本機，讀取序號", .serial),
            ("打开时钟", .clock), ("打开备忘录", .notes), ("Open Calculator", .calculator)
        ]
        for (input, destination) in cases {
            let route = try XCTUnwrap(LiveNavigation.parse(input), input)
            XCTAssertEqual(route.destination, destination, input)
            XCTAssertEqual(route.plan.steps.first?.value, destination.identifier)
        }
        XCTAssertEqual(LiveNavigation.parse("在桌面找设置")?.launch, .home)
        XCTAssertEqual(LiveNavigation.parse("下拉搜索设置")?.launch, .spotlight)
    }

    func testNeverRunPartialOrOutOfScopeAction() {
        for input in ["", "打开设置然后", "不要打开设置", "设置里删除数据", "open passwords",
                      "open settings and buy", "打开设置然后点允许", "打开 com.example.App",
                      "打开设置，输入密码", "点开本机，发送序列号", "我的序列号发给其他人"] {
            XCTAssertNil(LiveNavigation.parse(input), input)
        }
        XCTAssertTrue(LiveNavigation.mentionsSerial("不要把序列号发到云端"))
        XCTAssertTrue(LiveNavigation.mentionsSerial("my SERIAL NUMBER"))
    }

    func testSerialReadRequiresValueAndLocalOnlySpeech() throws {
        let route = LiveNavigation(.serial)
        for value in ["", "序列号", "1234", "iPhone 17 Pro", "26.4.1", "ABCDE123456789000"] {
            XCTAssertNil(route.reply(.init(count: 3, label: "Serial Number", value: value, returned: false),
                                     locale: Locale(identifier: "zh-CN")))
        }
        let evidence = DeviceReceipt(count: 3, label: "序列号", value: "AB123456CD", returned: false)
        let reply = try XCTUnwrap(route.reply(evidence, locale: Locale(identifier: "zh-CN")))
        XCTAssertTrue(reply.speech.contains("A，B，1，2"))
        XCTAssertFalse(reply.history.contains("AB123456CD"))
        XCTAssertFalse(evidence.verifies(.verification))
    }

    func testVoiceKeepsListeningAndInterruptionRejectsStaleResult() throws {
        var engine = VoiceTurnEngine()
        _ = engine.startOrInterrupt()
        for command in ["打开设置","通用","关于本机","序列号"] {
            _ = engine.finishUtterance(command)
            let id = engine.activeGeneration
            XCTAssertTrue(engine.beginLocalRun(generation: id))
            XCTAssertEqual(engine.finishLocalRun(history: "Local", speech: "spoken", generation: id, speak: true),
                           [.speak(text: "spoken", generation: id)])
            XCTAssertEqual(engine.didFinishSpeaking(generation: id), [.startListening])
            XCTAssertNil(engine.previousExchange)
            XCTAssertFalse(engine.messages.contains(where: { $0.text == "spoken" }))
        }
        _ = engine.finishUtterance("通用")
        let id = engine.activeGeneration
        XCTAssertTrue(engine.beginLocalRun(generation: id))
        XCTAssertEqual(engine.bargeIn(), [.cancelInFlightRequest, .startListening])
        XCTAssertEqual(engine.finishLocalRun(history: "Late", speech: "Late", generation: id, speak: true), [])
        XCTAssertEqual(engine.phase, .listening)
        _ = engine.finishUtterance("序列号")
        XCTAssertTrue(engine.beginLocalRun(generation: engine.activeGeneration))
        XCTAssertEqual(engine.stopAll(), [.cancelInFlightRequest])
        XCTAssertEqual(engine.phase, .idle)
    }

    func testSameSocketMultipleReceiptsRejectsManualSubstitution() async throws {
        let listener = try DeviceListener(interrupted: { false })
        let work = Task.detached {
            let first = LiveNavigation(.settings), second = LiveNavigation(.general)
            let one = try listener.receive(plan: first.plan, owner: "app.owner", live: first) { _ in }
            XCTAssertThrowsError(try listener.receive(plan: .verification, owner: "app.owner") { _ in })
            XCTAssertThrowsError(try listener.receive(plan: first.plan, owner: "app.owner", live: second) { _ in })
            XCTAssertThrowsError(try listener.receive(plan: second.plan, owner: "other.owner", live: second) { _ in })
            let two = try listener.receive(plan: second.plan, owner: "app.owner", live: second) { _ in }
            return [one.label, two.label]
        }
        let client = try RunnerChannel(ticket: listener.ticket)
        try client.authorize(0)
        let receipt = DeviceReceipt(count: 1, label: "General", value: "", returned: false)
        try client.finish(receipt)
        XCTAssertThrowsError(try client.finish(receipt))
        try client.nextLiveOrder()
        XCTAssertEqual(client.order.live?.destination, .general)
        try client.authorize(0)
        try client.authorize(1)
        try client.finish(.init(count: 2, label: "About", value: "", returned: false))
        let labels = try await work.value
        XCTAssertEqual(labels, ["General", "About"])
    }

    func testAssistantOutageStillAcceptsPhoneCommands() {
        var engine = VoiceTurnEngine()
        _ = engine.startOrInterrupt()
        _ = engine.finishUtterance("Question")
        let previous = engine.activeGeneration
        XCTAssertEqual(engine.recoverLiveQuestion(generation: previous, message: "Offline", speak: false), [.startListening])
        _ = engine.finishUtterance("打开设置")
        XCTAssertTrue(engine.beginLocalRun(generation: engine.activeGeneration))
        XCTAssertEqual(engine.recoverLiveQuestion(generation: previous, message: "Stale", speak: true), [])
        XCTAssertEqual(engine.phase, .running)
        _ = engine.stopAll()
        _ = engine.submitTyped("Text question")
        XCTAssertEqual(engine.recoverLiveQuestion(generation: engine.activeGeneration, message: "Offline", speak: true), [])
        XCTAssertFalse(engine.isVoiceTurn)
    }

    func testCorrectionsAndPause() {
        var request = SpokenRequest()
        XCTAssertEqual(request.receive("打开设置，不对，打开时钟"), .command("打开时钟"))
        XCTAssertEqual(request.receive("打开设置"), .waiting)
        XCTAssertLessThan(SpokenRequest.pause(after: "打开设置"), .milliseconds(600))
        XCTAssertGreaterThan(SpokenRequest.pause(after: "打开设置然后"), .seconds(1))
    }
}
