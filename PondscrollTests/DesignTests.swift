//
//  DesignTests.swift
//  PondscrollTests
//

import Testing
import SwiftUI
@testable import Pondscroll

/// Chunk 0 smoke tests. These exist to prove the test harness is wired up and
/// that the Design tokens resolve on every platform the app targets — real
/// coverage starts with the API client in Chunk 1.
@Suite("Design tokens")
struct DesignTests {

    @Test("Spacing follows a 4pt grid")
    func spacingIsOnGrid() {
        let values: [CGFloat] = [
            Spacing.tight, Spacing.small, Spacing.medium,
            Spacing.large, Spacing.section,
        ]
        for value in values {
            #expect(value.truncatingRemainder(dividingBy: 4) == 0)
        }
    }

    @Test("Spacing increases monotonically")
    func spacingIsOrdered() {
        #expect(Spacing.tight < Spacing.small)
        #expect(Spacing.small < Spacing.medium)
        #expect(Spacing.medium < Spacing.large)
        #expect(Spacing.large < Spacing.section)
    }

    @Test("Sidebar width constraints are coherent")
    func sidebarWidthsAreCoherent() {
        #expect(Metrics.sidebarMinWidth < Metrics.sidebarIdealWidth)
        #expect(Metrics.sidebarIdealWidth < Metrics.sidebarMaxWidth)
    }

    @Test("Tap targets meet the 44pt accessibility minimum")
    func tapTargetIsAccessible() {
        #expect(Metrics.tapTarget >= 44)
    }

    @Test("Adaptive colors resolve in both appearances")
    func adaptiveColorsResolve() {
        let light = Palette.primaryText.resolve(in: EnvironmentValues())
        var darkEnvironment = EnvironmentValues()
        darkEnvironment.colorScheme = .dark
        let dark = Palette.primaryText.resolve(in: darkEnvironment)

        // Primary text must invert between appearances, not stay fixed.
        #expect(light != dark)
    }
}
