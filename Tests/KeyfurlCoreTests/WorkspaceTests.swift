import Foundation
import XCTest
import KeyfurlCore

final class WorkspaceTests: XCTestCase {
    private var targets: [WorkspaceTarget] {
        [
            .init(kind: .application, value: "/Applications/Safari.app"),
            .init(kind: .website, value: "example.org", browser: .edge, browserProfile: "Profile 1", privateBrowsing: true),
            .init(kind: .file, value: "/tmp/")
        ]
    }

    func testWorkspaceOrderAndWebOptionsRoundTripAsMenuOrDirect() throws {
        var entry = Entry(name: "工作", kind: .workspace, key: "w", targets: targets)
        let menu = Config(menu: [entry])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(menu)), menu)
        entry.shortcut = .init(key: "u", modifiers: [.option])
        entry.key = nil
        let config = Config(hotkeys: [entry])
        XCTAssertEqual(try ConfigStore.decode(ConfigStore.encoded(config)), config)
        XCTAssertEqual(entry.targets.map(\.entry.kind), [.application, .website, .file])
        XCTAssertTrue(entry.targets[1].entry.privateBrowsing)
        XCTAssertEqual(entry.targets[0].entry.applicationMode, .toggle)
    }

    func testCountBoundsDuplicatesAndForeignPropertiesAreRejected() throws {
        var item = Entry(name: "一组", kind: .workspace, key: "w")
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.targets = (1...12).map { WorkspaceTarget(kind: .website, value: "example.org/\($0)") }
        XCTAssertNil(ConfigStore.targetIssue(for: item))
        item.targets.append(WorkspaceTarget(kind: .file, value: "/tmp"))
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.targets = [item.targets[0], item.targets[0]]
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.targets = targets
        item.value = "example.org"
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
        item.kind = .website
        XCTAssertNotNil(ConfigStore.targetIssue(for: item))
    }

    func testUnsafeAndNestedTargetsCannotEnterThroughImport() throws {
        for target: WorkspaceTarget in [
            .init(kind: .file, value: "/tmp/a.command"), .init(kind: .application, value: "/bad/Terminal.app"),
            .init(kind: .application, value: "/Applications/iTerm.app"), .init(kind: .website, value: "file:///tmp"),
            .init(kind: .website, value: "example.org", browser: .chrome, browserProfile: "../flag"),
            .init(kind: .file, value: "/tmp", browser: .safari)
        ] {
            let entry = Entry(name: "危险", kind: .workspace, key: "w", targets: [target])
            XCTAssertThrowsError(try ConfigStore.decode(JSONEncoder().encode(Config(menu: [entry]))))
        }
        let json = try JSONEncoder().encode(targets[0])
        for key in ["targets", "children", "query", "shortcut", "arguments", "script", "command"] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            object[key] = []
            XCTAssertThrowsError(try JSONDecoder().decode(WorkspaceTarget.self, from: JSONSerialization.data(withJSONObject: object)))
        }
        let nested = Data(String(decoding: json, as: UTF8.self).replacingOccurrences(of: "application", with: "workspace").utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkspaceTarget.self, from: nested))
    }

    func testReorderIsLocalAndPreservesIDs() throws {
        let list = targets
        var entry = Entry(kind: .workspace, targets: list)
        XCTAssertTrue(entry.moveTarget(list[2].id, to: list[0].id))
        XCTAssertEqual(entry.targets, [list[2], list[0], list[1]])
        XCTAssertFalse(entry.moveTarget(list[0].id, to: UUID()))
        XCTAssertFalse(entry.moveTarget(list[0].id, to: list[0].id))
        XCTAssertEqual(entry.targets, [list[2], list[0], list[1]])
    }

    func testFailureReportIsBoundedAndKeepsOriginalIndices() throws {
        var report = WorkspaceReport()
        XCTAssertNil(report.message)
        for (index, item) in targets.enumerated() { report.failed(item, at: index) }
        let message = try XCTUnwrap(report.message)
        XCTAssertTrue(message.contains("3 个目标"))
        XCTAssertTrue(message.contains("第1项「Safari」"))
        XCTAssertTrue(message.contains("第2项「example.org」"))
        XCTAssertFalse(message.contains("第3项"))
    }

    func testFoldersOpenInOrderAndOnlyFailuresProduceASummary() {
        let list: [WorkspaceTarget] = [
            .init(kind: .file, value: "/tmp/甲/"), .init(kind: .file, value: "/tmp/丢失.pdf"),
            .init(kind: .file, value: "/tmp/乙/"), .init(kind: .website, value: "example.org")
        ]
        onMainActor {
            for fail in [false, true] {
                var visited = [UUID]()
                do {
                    let report = try await WorkspaceTasks.run(list) { entry in
                        visited.append(entry.id)
                        if fail && entry.id == list[1].id { throw CocoaError(.fileNoSuchFile) }
                    }
                    XCTAssertEqual(visited, list.map(\.id))
                    XCTAssertEqual(report.failures, fail ? ["第2项「丢失.pdf」"] : [])
                    XCTAssertEqual(report.message, fail ? "1 个目标未能打开，第2项「丢失.pdf」。" : nil)
                } catch { XCTFail("工作区汇总失败：\(error)") }
            }
        }
    }

    func testSleepAndSessionLossCancelAllRunsEvenIfRequestsReturnAfterResume() {
        let list = targets
        onMainActor {
            for reason in [SystemSuspension.Reason.sleeping, .inactiveSession] {
                var state = SystemSuspension()
                let tasks = WorkspaceTasks()
                let requests = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
                var pending = requests.stream.makeAsyncIterator()
                var sent = [[UUID](), [UUID]()]
                // 同一工作区触发两次，分别等在第一个和第二个已发出的请求上。
                let runs = sent.indices.map { index in
                    self.startExpectingCancellation(list, in: tasks) { item in
                        sent[index].append(item.id)
                        if sent[index].count == index + 1 {
                            await withCheckedContinuation { reply in requests.continuation.yield(reply) }
                        }
                    }
                }
                let first = await pending.next()
                let second = await pending.next()
                XCTAssertFalse(tasks.isEmpty)
                if state.set(reason, active: true) == .suspend { tasks.cancelAll() }
                XCTAssertTrue(tasks.isEmpty)
                XCTAssertTrue(runs.allSatisfy(\.isCancelled))
                XCTAssertEqual(state.set(reason, active: false), .resume)

                first?.resume()
                second?.resume()
                for run in runs { await run.value }
                XCTAssertEqual(sent, [[list[0].id], [list[0].id, list[1].id]])

                var reopened = [UUID]()
                await tasks.start {
                    let report = try? await WorkspaceTasks.run(list) { reopened.append($0.id) }
                    XCTAssertEqual(report, WorkspaceReport())
                }.value
                XCTAssertEqual(reopened, list.map(\.id))
                XCTAssertTrue(tasks.isEmpty)
            }
        }
    }

    func testCancellationBeforeFirstDispatch() {
        onMainActor {
            let tasks = WorkspaceTasks()
            let queued = tasks.start { XCTFail("取消后不应启动工作区") }
            tasks.cancelAll()
            await queued.value
            XCTAssertTrue(tasks.isEmpty)
        }
    }

    func testOrdinaryFailuresContinueButCancellationDuringLastRequestSuppressesReport() {
        let list = targets
        onMainActor {
            let tasks = WorkspaceTasks()
            var sent = [UUID]()
            await self.startExpectingCancellation(list, in: tasks) { item in
                sent.append(item.id)
                if sent.count == list.count { tasks.cancelAll() }
                throw CocoaError(.fileNoSuchFile)
            }.value
            XCTAssertEqual(sent, list.map(\.id))
            XCTAssertTrue(tasks.isEmpty)
        }
    }

    @MainActor
    private func startExpectingCancellation(_ list: [WorkspaceTarget], in tasks: WorkspaceTasks,
                                            open: @escaping @MainActor (Entry) async throws -> Void) -> Task<Void, Never> {
        tasks.start {
            do {
                _ = try await WorkspaceTasks.run(list, open: open)
                XCTFail("挂起后工作区应以取消结束")
            } catch is CancellationError {}
            catch { XCTFail(error.localizedDescription) }
        }
    }

    // 命令行工具环境的测试登记只接受同步方法。
    private func onMainActor(_ body: @escaping @MainActor () async -> Void) {
        let finished = expectation(description: "工作区执行结束")
        Task { @MainActor in
            await body()
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }
}
