import XCTest
@testable import ProEdit

/// Same checks as the Android app's model tests, so both apps follow the same rules.
final class ProjectEditsTests: XCTestCase {
    private func clip(_ id: String, _ dur: Int64, start: Int64 = 0, end: Int64? = nil, speed: Float = 1) -> Clip {
        var c = Clip(id: id, uri: "file://\(id)", sourceDurationMs: dur, startMs: start, endMs: end ?? dur)
        c.speed = speed
        return c
    }

    private lazy var project = Project(id: "p", name: "Test", clips: [clip("a", 10_000), clip("b", 5_000, start: 1_000, end: 4_000)])

    func testDurationAddsTrimmedClips() { XCTAssertEqual(project.durationMs, 13_000) }

    func testLocateFindsClipAndOffset() {
        XCTAssertEqual(project.locate(0), ClipPosition(index: 0, offsetMs: 0))
        XCTAssertEqual(project.locate(10_000), ClipPosition(index: 1, offsetMs: 0))
        XCTAssertEqual(project.locate(12_500), ClipPosition(index: 1, offsetMs: 2_500))
        XCTAssertEqual(project.locate(99_000), ClipPosition(index: 1, offsetMs: 3_000))
    }

    func testSplitMakesTwoClipsWithSameTotal() throws {
        let r = try XCTUnwrap(project.split(at: 11_000))
        XCTAssertEqual(r.project.clips.count, 3)
        XCTAssertEqual(r.project.durationMs, 13_000)
        let first = r.project.clips[1], second = r.project.clips[2]
        XCTAssertEqual(first.startMs, 1_000); XCTAssertEqual(first.endMs, 2_000)
        XCTAssertEqual(second.startMs, 2_000); XCTAssertEqual(second.endMs, 4_000)
        XCTAssertEqual(r.selectClipId, second.id)
    }

    func testSplitTooCloseToEdgeIsRefused() {
        XCTAssertNil(project.split(at: 100))
        XCTAssertNil(project.split(at: 9_900))
    }

    func testSpeedChangesTimelineLengthAndSplitPoint() throws {
        let fast = Project(name: "s", clips: [clip("a", 10_000, speed: 2)])
        XCTAssertEqual(fast.durationMs, 5_000)
        let r = try XCTUnwrap(fast.split(at: 2_000)) // 2s on the timeline = 4s in the source
        XCTAssertEqual(r.project.clips[0].endMs, 4_000)
        XCTAssertEqual(r.project.durationMs, 5_000)
    }

    func testTrimIsClamped() throws {
        let r = try XCTUnwrap(project.trimClip("a", startMs: -500, endMs: 5_000))
        XCTAssertEqual(r.project.clips[0].startMs, 0)
        XCTAssertEqual(r.project.clips[0].endMs, 5_000)
        XCTAssertNil(project.trimClip("a", startMs: -10, endMs: 50_000)) // same range after clamping
        let r2 = try XCTUnwrap(project.trimClip("a", startMs: 9_900, endMs: 9_950))
        XCTAssertEqual(r2.project.clips[0].durationMs, minClipMs)
    }

    func testDeleteAndDuplicate() throws {
        let dup = try XCTUnwrap(project.duplicateClip("a"))
        XCTAssertEqual(dup.project.clips.map(\.id), ["a", dup.selectClipId!, "b"])
        let del = try XCTUnwrap(dup.project.deleteClip("a"))
        XCTAssertEqual(del.project.clips.count, 2)
    }

    func testMoveClip() throws {
        let r = try XCTUnwrap(project.moveClip("a", to: 1))
        XCTAssertEqual(r.project.clips.map(\.id), ["b", "a"])
    }

    func testUndoRedo() {
        var h = EditHistory(project)
        XCTAssertFalse(h.canUndo)
        let split = project.split(at: 5_000)!.project
        h.push(split)
        XCTAssertTrue(h.canUndo)
        XCTAssertEqual(h.undo(), project)
        XCTAssertEqual(h.redo(), split)
        _ = h.undo()
        h.push(project.deleteClip("b")!.project)
        XCTAssertFalse(h.canRedo)
    }

    func testAudioIsCutToVideoEnd() {
        let song = AudioTrack(id: "m", uri: "file://m", name: "Song", sourceDurationMs: 60_000)
        let p = project.addAudio(song, at: 3_000)
        XCTAssertEqual(p.audio[0].offsetMs, 3_000)
        XCTAssertEqual(p.audio[0].durationMs, 10_000)
        let shorter = p.deleteClip("a")!.project.fitOverlaysToVideo()
        XCTAssertEqual(shorter.audio.count, 0) // starts after the new end
    }

    func testTextIsKeptInsideVideo() {
        let p = project.addText(TextItem(id: "t", text: "Hi", startMs: 12_000, durationMs: 5_000))
        XCTAssertEqual(p.texts[0].startMs, 12_000)
        XCTAssertEqual(p.texts[0].durationMs, 1_000)
        XCTAssertEqual(p.texts(at: 12_500).count, 1)
        XCTAssertEqual(p.texts(at: 11_000).count, 0)
    }

    func testTransitionFades() {
        let p = project.updateClip("b") { $0.transitionIn = .fadeBlack }
        XCTAssertEqual(p.transitionFade(5_000).factor, 1, accuracy: 0.001)
        XCTAssertEqual(p.transitionFade(10_000).factor, 0, accuracy: 0.001) // the cut itself is black
        XCTAssertLessThan(p.transitionFade(9_850).factor, 0.6)
        XCTAssertTrue((0.4...0.6).contains(p.transitionFade(10_150).factor))
    }

    func testLanesSeparateOverlaps() {
        let items: [(Int64, Int64)] = [(0, 5), (3, 8), (6, 9)]
        XCTAssertEqual(packLanes(items, start: { $0.0 }, end: { $0.1 }), [0, 1, 0])
    }

    func testColorMatrix() {
        let id = ColorMath.forSettings(ColorSettings())
        let same = ColorMath.apply(id, 0.2, 0.4, 0.6)
        XCTAssertEqual(same.0, 0.2, accuracy: 0.0001); XCTAssertEqual(same.2, 0.6, accuracy: 0.0001)
        let mono = ColorMath.forSettings(ColorSettings(saturation: -1))
        let (r, g, b) = ColorMath.apply(mono, 1, 0, 0)
        XCTAssertEqual(r, g, accuracy: 0.0001); XCTAssertEqual(g, b, accuracy: 0.0001)
        let bright = ColorMath.forSettings(ColorSettings(brightness: 1))
        XCTAssertEqual(ColorMath.apply(bright, 0.5, 0.5, 0.5).0, 0.75, accuracy: 0.0001)
        XCTAssertEqual(ColorMath.apply(ColorMath.withFade(id, factor: 0, toWhite: false), 0.7, 0.7, 0.7).0, 0, accuracy: 0.0001)
        XCTAssertEqual(ColorMath.apply(ColorMath.withFade(id, factor: 0, toWhite: true), 0.2, 0.2, 0.2).1, 1, accuracy: 0.0001)
    }

    func testOutputSizes() {
        XCTAssertEqual(outputSize(aspect: 9.0 / 16.0, shortSide: 1080), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(outputSize(aspect: 16.0 / 9.0, shortSide: 720), CGSize(width: 1280, height: 720))
        XCTAssertEqual(outputSize(aspect: 1, shortSide: 1080), CGSize(width: 1080, height: 1080))
    }

    func testOldProjectFilesStillLoad() throws {
        let json = #"{"id":"x","name":"Old","clips":[{"id":"c","uri":"u","sourceDurationMs":1000,"startMs":0,"endMs":1000}]}"#
        let p = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        XCTAssertEqual(p.clips[0].speed, 1)
        XCTAssertEqual(p.canvas, .original)
    }

    func testSaveAndLoadRoundTrip() throws {
        var p = project.addText(TextItem(text: "Hi", startMs: 0))
        p.canvas = .portrait4x5
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    func testFormats() {
        XCTAssertEqual(formatDuration(42_000), "0:42")
        XCTAssertEqual(formatDuration(3_723_000), "1:02:03")
        XCTAssertEqual(formatPrecise(3_456), "0:03.4")
        XCTAssertEqual(formatSpeed(0.25), "0.25x")
        XCTAssertEqual(formatSpeed(2), "2x")
    }
}

final class TemplateTests: XCTestCase {
    private func project() -> Project {
        Project(name: "p", clips: [Clip(uri: "a", sourceDurationMs: 10_000), Clip(uri: "b", sourceDurationMs: 5_000)])
    }

    func testTravelIsLandscapeWarmWithTitle() {
        let p = project().applyTemplate(.travel)
        XCTAssertEqual(p.canvas, .landscape16x9)
        XCTAssertTrue(p.clips.allSatisfy { $0.color.preset == .warm })
        XCTAssertEqual(p.texts.count, 1)
        XCTAssertEqual(p.texts.first?.text, "My trip")
        XCTAssertEqual(p.texts.first?.startMs, 0)
    }

    func testBirthdayIsPortraitVividHighlight() {
        let p = project().applyTemplate(.birthday)
        XCTAssertEqual(p.canvas, .portrait9x16)
        XCTAssertTrue(p.clips.allSatisfy { $0.color.preset == .vivid })
        XCTAssertEqual(p.texts.first?.style, .highlight)
    }

    func testVlogKeepsOriginalLookWithBoxTitle() {
        let p = project().applyTemplate(.vlog)
        XCTAssertEqual(p.canvas, .portrait9x16)
        XCTAssertTrue(p.clips.allSatisfy { $0.color.preset == .original })
        XCTAssertEqual(p.texts.first?.text, "Day in my life")
        XCTAssertEqual(p.texts.first?.style, .box)
    }
}
