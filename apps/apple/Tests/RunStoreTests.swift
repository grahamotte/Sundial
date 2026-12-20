import XCTest
@testable import SundialCore

final class RunStoreTests: XCTestCase {
    private var directory: URL!
    private var store: RunStore!
    private let job = Job(name: "Backup", command: "echo hi")

    override func setUp() {
        directory = makeTemporaryDirectory().appending(path: "Runs", directoryHint: .isDirectory)
        store = RunStore(directory: directory)
    }

    func testBeginAndFinish() throws {
        let started = utcDate(2026, 10, 25, 12)
        let record = try store.begin(job: job, processID: 42, now: started)
        XCTAssertTrue(record.id.hasPrefix("1792929600000-"))
        XCTAssertEqual(store.records(), [record])
        XCTAssertEqual(store.log(for: record.id), "")
        XCTAssertNil(record.commandStartedAt)
        XCTAssertEqual(record.sleeps, [])

        let commandStarted = try store.startCommand(record, now: started.addingTimeInterval(60))
        XCTAssertEqual(commandStarted.commandStartedAt, started.addingTimeInterval(60))
        XCTAssertEqual(store.records(), [commandStarted])

        let sleep = RunRecord.Sleep(at: started.addingTimeInterval(62), isOnPower: false)
        let slept = try store.addSleep(sleep, to: commandStarted)
        XCTAssertEqual(slept.sleeps, [sleep])
        XCTAssertEqual(store.records(), [slept])

        let finished = try store.finish(slept, exitCode: 1, signal: nil, now: started.addingTimeInterval(65))
        XCTAssertEqual(store.records(), [finished])
        XCTAssertEqual(finished.exitCode, 1)
        XCTAssertEqual(finished.duration(), 5)
        XCTAssertEqual(finished.wait(), 60)
        XCTAssertEqual(finished.sleeps, [sleep])
        XCTAssertEqual(finished.jobName, "Backup")
        XCTAssertEqual(finished.processID, 42)
    }

    func testFinishRecordsAStop() throws {
        let started = utcDate(2026, 10, 25, 9, 2, 10)
        let record = try store.startCommand(store.begin(job: job, processID: 42, now: started), now: started)
        let stopped = try store.finish(record, exitCode: nil, signal: 15, stopped: true, now: started.addingTimeInterval(30))
        XCTAssertEqual(store.records(), [stopped])
        XCTAssertTrue(stopped.stopped)
        XCTAssertEqual(stopped.signal, 15)
        XCTAssertEqual(stopped.duration(), 30)
        XCTAssertEqual(store.records()[0].status { _ in false }, .stopped)
        XCTAssertFalse(try store.finish(record, exitCode: 0, signal: nil, now: started).stopped)
    }

    func testSkipFinishesWithoutStartingTheCommand() throws {
        let started = utcDate(2026, 10, 25, 9, 2, 10)
        let record = try store.begin(job: job, processID: 42, now: started)
        let skipped = try store.skip(record, now: started)
        XCTAssertEqual(store.records(), [skipped])
        XCTAssertTrue(skipped.skipped)
        XCTAssertNil(skipped.commandStartedAt)
        XCTAssertEqual(skipped.finishedAt, started)
        XCTAssertNil(skipped.exitCode)
        XCTAssertEqual(skipped.status { _ in true }, .skipped)
        XCTAssertEqual(store.records()[0].status { _ in false }, .skipped)
    }

    func testRecordsWithoutSleepsAreLegacyRunsWhoseCommandStartedWhenTheyFired() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {"command":"true","exitCode":0,"finishedAt":800000005,"id":"legacy","jobID":"\(UUID().uuidString)","jobName":"Job","processID":3,"startedAt":800000000}
        """
        try Data(json.utf8).write(to: directory.appending(path: "legacy.json"))
        let record = try XCTUnwrap(store.records().first)
        XCTAssertEqual(record.commandStartedAt, record.startedAt)
        XCTAssertEqual(record.sleeps, [])
        XCTAssertEqual(record.duration(), 5)
        XCTAssertEqual(record.status { _ in false }, .succeeded)
    }

    func testRecordsAreNewestFirstAndSkipCorruptFiles() throws {
        let older = try store.begin(job: job, processID: 1, now: utcDate(2026, 10, 1))
        let newer = try store.begin(job: job, processID: 1, now: utcDate(2026, 10, 2))
        try Data("{".utf8).write(to: directory.appending(path: "broken.json"))
        XCTAssertEqual(store.records().map(\.id), [newer.id, older.id])
    }

    func testLogReadsTail() throws {
        let record = try store.begin(job: job, processID: 1)
        try Data("hello world".utf8).write(to: store.logURL(record.id))
        XCTAssertEqual(store.log(for: record.id), "hello world")
        XCTAssertEqual(store.log(for: record.id, limit: 5), "world")
        XCTAssertEqual(store.log(for: "missing"), "")
    }

    func testFinishTrimsOversizedLogs() throws {
        let record = try store.begin(job: job, processID: 1)
        let size = RunStore.maxLogBytes + 10
        try Data((String(repeating: "a", count: 10) + String(repeating: "b", count: RunStore.maxLogBytes)).utf8).write(to: store.logURL(record.id))
        _ = try store.finish(record, exitCode: 0, signal: nil)
        let log = store.log(for: record.id, limit: Int.max)
        let marker = "[Sundial trimmed 10 earlier bytes of output]\n"
        XCTAssertTrue(log.hasPrefix(marker))
        XCTAssertEqual(log.dropFirst(marker.count), Substring(String(repeating: "b", count: size - 10)))
    }

    func testPruneRemovesRunsOlderThanRetention() throws {
        let now = utcDate(2026, 10, 31)
        let old = try store.begin(job: job, processID: 1, now: now.addingTimeInterval(-RunStore.retention - 1))
        let recent = try store.begin(job: job, processID: 1, now: now.addingTimeInterval(-RunStore.retention + 60))
        store.prune(now: now)
        XCTAssertEqual(store.records().map(\.id), [recent.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.logURL(old.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.logURL(recent.id).path))
    }

    func testPruneKeepsFreshOrphanLogsAndRemovesStaleOnes() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fresh = store.logURL("fresh")
        let stale = store.logURL("stale")
        try Data().write(to: fresh)
        try Data().write(to: stale)
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-RunStore.retention - 60)], ofItemAtPath: stale.path)
        store.prune(now: now)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    func testDeleteRemovesOnlyThatJobsRuns() throws {
        let other = Job(name: "Other", command: "true")
        let mine = try store.begin(job: job, processID: 1)
        let theirs = try store.begin(job: other, processID: 1)
        store.delete(jobID: job.id)
        XCTAssertEqual(store.records().map(\.id), [theirs.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.logURL(mine.id).path))
    }
}
