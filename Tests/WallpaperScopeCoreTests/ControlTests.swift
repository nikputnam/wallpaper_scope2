import CoreMIDI
import Foundation
import Testing

@testable import WallpaperScopeCore

@MainActor
@Suite struct MidiMapTests {
    @Test func knobsSweepTheirSliderRanges() {
        let p = Parameters()
        #expect(MidiMap.apply(control: 14, value: 0, to: p).isEmpty)
        #expect(p.latticeScale == 4)
        _ = MidiMap.apply(control: 14, value: 127, to: p)
        #expect(p.latticeScale == 600)

        _ = MidiMap.apply(control: 9, value: 0, to: p)
        #expect(p.logMix == -1)
        _ = MidiMap.apply(control: 16, value: 127, to: p)
        #expect(p.latticeAngle == .pi)
        _ = MidiMap.apply(control: 10, value: 127, to: p)
        _ = MidiMap.apply(control: 21, value: 0, to: p)
        #expect(p.valueB == 1 && p.valueM == 0)
    }

    /// These three do not follow the slider ranges in the OF app, and so not here either.
    @Test func theOddlyScaledKnobs() {
        let p = Parameters()
        _ = MidiMap.apply(control: 20, value: 127, to: p)
        #expect(p.latticeAspectRatio == 127.0 / 64)  // past the slider's maximum of 1
        _ = MidiMap.apply(control: 8, value: 64, to: p)
        #expect(p.inputs[0].angle == .pi / 2)  // knob at the middle = camera upright
        _ = MidiMap.apply(control: 19, value: 127, to: p)
        #expect(p.inputs[0].scale == 3)
    }

    @Test func symmetryKnobReachesEveryGroupAndRestartsTheLoop() {
        let p = Parameters()
        var seen = Set<Int>()
        for value in 0...127 {
            let actions = MidiMap.apply(control: 22, value: value, to: p)
            if seen.insert(p.symmetryID).inserted, p.symmetryID != 2 || value > 0 {
                _ = actions
            }
        }
        #expect(seen == Set(0...16))

        p.symmetryID = 0
        #expect(MidiMap.apply(control: 22, value: 127, to: p) == [.copyPatternToFeedback])
        #expect(p.symmetryID == 16)
        #expect(MidiMap.apply(control: 22, value: 127, to: p).isEmpty)  // no change, no restart
    }

    @Test func buttonsActOnPressOnly() {
        let p = Parameters()
        _ = MidiMap.apply(control: 23, value: 127, to: p)
        #expect(p.checkerboard)
        _ = MidiMap.apply(control: 23, value: 0, to: p)  // release
        #expect(p.checkerboard)
        _ = MidiMap.apply(control: 23, value: 127, to: p)
        #expect(!p.checkerboard)

        _ = MidiMap.apply(control: 28, value: 127, to: p)
        #expect(!p.autoBrightness)
        #expect(MidiMap.apply(control: 29, value: 127, to: p) == [.reloadShaders])
        #expect(MidiMap.apply(control: 30, value: 127, to: p) == [.grabScreen])
        #expect(MidiMap.apply(control: 31, value: 127, to: p) == [.clearFeedback(opaque: false)])
        #expect(MidiMap.apply(control: 31, value: 0, to: p).isEmpty)
    }

    @Test func controlModeSelectsWhichKnobsAreLive() {
        let p = Parameters()
        _ = MidiMap.apply(control: 3, value: 64, to: p)
        #expect(p.coneRadius == 1)  // lattice mode: cone knobs are dead

        p.controlMode = .cone
        _ = MidiMap.apply(control: 3, value: 64, to: p)
        _ = MidiMap.apply(control: 14, value: 0, to: p)
        #expect(p.coneRadius == 0.5)
        #expect(p.latticeScale == 200)  // and lattice knobs are dead in cone mode

        p.controlMode = .input
        _ = MidiMap.apply(control: 14, value: 0, to: p)
        #expect(p.latticeScale == 200)
    }
}

@MainActor
@Suite struct KeyMapTests {
    @Test func keys() {
        let p = Parameters()
        #expect(KeyMap.apply(key: " ", to: p) == [])
        #expect(p.paused)
        #expect(KeyMap.apply(key: "3", to: p) == [])
        #expect(p.controlMode == .cone)
        #expect(KeyMap.apply(key: "c", to: p) == [.clearFeedback(opaque: true)])
        #expect(KeyMap.apply(key: "g", to: p) == [.grabScreen])
        _ = KeyMap.apply(key: "s", to: p)
        _ = KeyMap.apply(key: "h", to: p)
        #expect(!p.spin && p.hideCone)
        #expect(KeyMap.apply(key: "q", to: p) == nil)  // not ours: passed on
    }
}

@Suite struct LatticeFileTests {
    // Exactly what ofApp::grabScreen() wrote.
    let sample = """
        #output_1883872436_320210
        symmetry\tP4G
        e1\t182.857\t0
        e2\t-7.99e-06\t182.857
        e1length\t200
        lattice_rotation\t0
        lattice_angle\t1.0472
        lattice_aspect_ratio\t1
        WW\t1280
        HH\t960
        origin\t690\t480
        """

    @Test func parsesAnOFGrabFile() throws {
        let file = try #require(LatticeFile(text: sample))
        #expect(file.group == .p4g)
        #expect(file.e1 == SIMD2(182.857, 0))
        #expect(file.e2 == SIMD2(-7.99e-06, 182.857))
    }

    @Test func doesNotConfuseGroupsThatSharePrefixes() {
        for group in SymmetryGroup.allCases {
            let file = LatticeFile(text: "symmetry \(group.label)\ne1 1 0\ne2 0 1")
            #expect(file?.group == group)
        }
    }

    @Test func rejectsIncompleteFiles() {
        #expect(LatticeFile(text: "symmetry P4\ne1 1 0") == nil)
        #expect(LatticeFile(text: "symmetry NOPE\ne1 1 0\ne2 0 1") == nil)
        #expect(LatticeFile(text: "hello") == nil)
    }

    @MainActor
    @Test func lockingALatticeFreezesItAgainstTheSliders() throws {
        let parameters = Parameters()
        let renderer = try Renderer(parameters: parameters)
        let saved = try #require(LatticeFile(text: sample))
        renderer.lockLattice(saved)
        parameters.latticeScale = 50
        _ = renderer.renderOffscreen()

        #expect(parameters.latticeLock && parameters.symmetryID == SymmetryGroup.p4g.rawValue)
        #expect(renderer.activeGroup == .p4g)
        #expect(renderer.lattice.e1 == saved.e1 && renderer.lattice.e2 == saved.e2)

        // A square lattice can carry a rectangular group, but not a hexagonal one.
        parameters.symmetryID = SymmetryGroup.pmm.rawValue
        _ = renderer.renderOffscreen()
        #expect(renderer.activeGroup == .pmm)
        parameters.symmetryID = SymmetryGroup.p6.rawValue
        _ = renderer.renderOffscreen()
        #expect(renderer.activeGroup == .pmm)
    }
}

@Suite struct MidiInputTests {
    @Test func decodesControlChangeWords() {
        // Type 2 (MIDI 1.0 channel voice), channel 3, CC 22 = 100.
        #expect(
            MidiInput.controlChange(fromUMP: 0x20B3_1664) == .init(channel: 3, control: 22, value: 100))
        #expect(MidiInput.controlChange(fromUMP: 0x2093_3C7F) == nil)  // note on
        #expect(MidiInput.controlChange(fromUMP: 0x10F8_0000) == nil)  // timing clock
        #expect(MidiInput.wordCount(ofUMP: 0x3016_0000) == 2)  // SysEx: two words
    }

    /// End to end through CoreMIDI: a virtual source appears, is connected to, and
    /// its control changes come out of drain() in order, with other traffic ignored.
    @Test func receivesFromAVirtualSource() async throws {
        let input = MidiInput()
        try #require(input.start(), "CoreMIDI is not available here")

        var client = MIDIClientRef()
        var source = MIDIEndpointRef()
        try #require(MIDIClientCreateWithBlock("wallpaper-scope-test" as CFString, &client, nil) == noErr)
        defer { MIDIClientDispose(client) }
        try #require(
            MIDISourceCreateWithProtocol(client, "wallpaper-scope-test-source" as CFString, ._1_0, &source) == noErr)
        defer { MIDIEndpointDispose(source) }

        // No run loop on this thread to deliver CoreMIDI's announcement, so ask.
        input.rescan()
        #expect(input.sourceNames.contains("wallpaper-scope-test-source"))

        var received: [MidiInput.ControlChange] = []
        for attempt in 0..<50 where received.count < 2 {
            try await Task.sleep(for: .milliseconds(100))
            if attempt % 5 == 0 {
                var list = MIDIEventList()
                var packet = MIDIEventListInit(&list, ._1_0)
                let words: [UInt32] = [0x2090_3C7F, 0x20B0_0E40 + UInt32(received.count), 0x20B0_1F7F]
                packet = MIDIEventListAdd(&list, 1024, packet, 0, words.count, words)
                MIDIReceivedEventList(source, &list)
            }
            received += input.drain()
        }

        #expect(received.count >= 2)
        #expect(received.first == .init(channel: 0, control: 14, value: 0x40))
        #expect(received.dropFirst().first == .init(channel: 0, control: 31, value: 127))
    }
}
