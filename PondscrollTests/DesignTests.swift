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

    // MARK: - Article list typography

    /// The shipped scale is the one the text styles used to give, so a change
    /// to an offset shows up here rather than on screen.
    @Test("Pane 2's default scale matches the text styles it replaced")
    func listScaleMatchesTheShippedSizes() {
        let typography = ListTypography.default

        #expect(typography.articleTitle == .system(size: 20, weight: .regular, design: .default))
        #expect(typography.listTitle == .system(size: 34, weight: .bold, design: .default))
        #expect(typography.listSubtitle == .system(size: 15, weight: .regular, design: .default))
        #expect(typography.dateHeader == .system(size: 12, weight: .semibold, design: .default))
        #expect(typography.articleSource == .system(size: 12, weight: .regular, design: .default))
        #expect(typography.articleTime == .system(size: 12, weight: .regular, design: .default))
    }

    @Test("A family choice reaches every role")
    func listFamilyAppliesThroughout() {
        let typography = ListTypography(fontSize: 17, family: .serif)

        #expect(typography.articleTitle == .system(size: 20, weight: .regular, design: .serif))
        #expect(typography.dateHeader == .system(size: 12, weight: .semibold, design: .serif))
    }

    /// The user's size and Dynamic Type compose — neither one replaces the
    /// other, which is the whole reason `ListTypography` carries a scale.
    @Test("Dynamic Type multiplies the chosen size")
    func listScaleFoldsInDynamicType() {
        let typography = ListTypography(fontSize: 20, family: .system, dynamicTypeScale: 1.5)

        #expect(typography.articleTitle == .system(size: 34.5, weight: .regular, design: .default))
    }

    /// Offsets, not ratios: the headline keeps its distance from the base at
    /// both ends of the range.
    @Test("Roles keep their distance from the base at any size")
    func listOffsetsAreConstant() {
        for size in [AppSettings.fontSizeRange.lowerBound, AppSettings.fontSizeRange.upperBound] {
            let typography = ListTypography(fontSize: size, family: .system)
            #expect(typography.articleTitle == .system(size: size + 3, weight: .regular, design: .default))
        }
    }

    /// The grey roles are the exception: they follow the user's size at a
    /// quarter of the rate, so the bottom of the range shrinks headlines without
    /// taking the source, time and date headers down to 7pt with them.
    @Test("Metadata roles scale slower than the headline")
    func listMetadataScalesSlowly() {
        let smallest = ListTypography(fontSize: AppSettings.fontSizeRange.lowerBound, family: .system)
        let largest = ListTypography(fontSize: AppSettings.fontSizeRange.upperBound, family: .system)

        #expect(smallest.articleSource == .system(size: 10.75, weight: .regular, design: .default))
        #expect(smallest.articleTime == .system(size: 10.75, weight: .regular, design: .default))
        #expect(smallest.dateHeader == .system(size: 10.75, weight: .semibold, design: .default))
        #expect(largest.articleSource == .system(size: 14.75, weight: .regular, design: .default))
        #expect(largest.dateHeader == .system(size: 14.75, weight: .semibold, design: .default))
    }

    /// Dynamic Type still multiplies what the slower rate produced — the two
    /// compose on the grey roles exactly as they do on the headline.
    @Test("Dynamic Type still reaches the metadata roles")
    func listMetadataFoldsInDynamicType() {
        let typography = ListTypography(fontSize: 17, family: .system, dynamicTypeScale: 1.5)

        #expect(typography.articleSource == .system(size: 18, weight: .regular, design: .default))
    }
}
