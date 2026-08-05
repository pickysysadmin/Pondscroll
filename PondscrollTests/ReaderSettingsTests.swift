//
//  ReaderSettingsTests.swift
//  PondscrollTests
//

import Testing
import Foundation
@testable import Pondscroll

/// Chunk 7's settings layer, as far as Chunk 6 built it.
///
/// The persistence is what's under test rather than the numbers themselves:
/// the reader's font has to survive a relaunch, and a relaunch is a second
/// `ReaderSettings` over the same storage.
@Suite("Reader settings")
@MainActor
struct ReaderSettingsTests {

    @Test("Empty storage yields the shipped defaults")
    func defaultsWithNothingStored() {
        let settings = ReaderSettings(storage: InMemorySettingsStore())

        #expect(settings.fontSize == ReaderSettings.defaultFontSize)
        #expect(settings.fontFamily == .system)
        #expect(settings.isDefault)
    }

    @Test("A change survives a relaunch")
    func changesPersist() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.fontSize = 21
        settings.fontFamily = .serif

        // A second instance over the same storage is what the next launch sees.
        let relaunched = ReaderSettings(storage: storage)
        #expect(relaunched.fontSize == 21)
        #expect(relaunched.fontFamily == .serif)
        #expect(!relaunched.isDefault)
    }

    @Test("Size steps stop at the ends of the range")
    func sizeStepsClamp() {
        let settings = ReaderSettings(storage: InMemorySettingsStore())

        settings.fontSize = ReaderSettings.fontSizeRange.upperBound
        #expect(!settings.canIncreaseFontSize)
        settings.increaseFontSize()
        #expect(settings.fontSize == ReaderSettings.fontSizeRange.upperBound)

        settings.fontSize = ReaderSettings.fontSizeRange.lowerBound
        #expect(!settings.canDecreaseFontSize)
        settings.decreaseFontSize()
        #expect(settings.fontSize == ReaderSettings.fontSizeRange.lowerBound)
    }

    @Test("An out-of-range size is clamped on the way to storage, not just on screen")
    func outOfRangeSizeIsClampedWhenStored() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)

        settings.fontSize = 400

        #expect(settings.fontSize == ReaderSettings.fontSizeRange.upperBound)
        // The clamped value is what was written — otherwise the next launch
        // reads 400 back and clamps it again forever.
        #expect(ReaderSettings(storage: storage).fontSize == ReaderSettings.fontSizeRange.upperBound)
    }

    @Test("A stored size from outside the range is clamped on read")
    func storedOutOfRangeSizeIsClampedOnRead() {
        // A build with a wider range, or a hand-edited plist.
        let storage = InMemorySettingsStore(
            doubles: ["ca.fizi.Pondscroll.reader.fontSize": 3]
        )
        #expect(ReaderSettings(storage: storage).fontSize == ReaderSettings.fontSizeRange.lowerBound)
    }

    @Test("An unrecognized font family falls back to the system font")
    func unknownFamilyFallsBack() {
        let storage = InMemorySettingsStore(
            strings: ["ca.fizi.Pondscroll.reader.fontFamily": "papyrus"]
        )
        #expect(ReaderSettings(storage: storage).fontFamily == .system)
    }

    @Test("Reset restores the defaults and persists them")
    func resetPersists() {
        let storage = InMemorySettingsStore()
        let settings = ReaderSettings(storage: storage)
        settings.fontSize = 24
        settings.fontFamily = .monospaced

        settings.reset()

        #expect(settings.isDefault)
        let relaunched = ReaderSettings(storage: storage)
        #expect(relaunched.fontSize == ReaderSettings.defaultFontSize)
        #expect(relaunched.fontFamily == .system)
    }
}
