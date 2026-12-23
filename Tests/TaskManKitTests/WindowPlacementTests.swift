// SPDX-License-Identifier: GPL-3.0-only
import CoreGraphics
import Testing

@testable import TaskManKit

@Suite struct WindowPlacementTests {
    /// A screen with a Dock of 80 points below its usable area, and a second one to its right.
    private let screen = CGRect(x: 0, y: 80, width: 1400, height: 800)
    private let second = CGRect(x: 1400, y: 0, width: 1900, height: 1000)
    private let small = CGSize(width: 240, height: 330)

    @Test func shrinksTowardsTheTopLeftCorner() {
        let full = CGRect(x: 100, y: 150, width: 1000, height: 700)
        #expect(
            WindowPlacement.shrunk(full, to: small, in: screen) == CGRect(x: 100, y: 520, width: 240, height: 330))
    }

    /// With many disks and networks the small window can be higher than a short full one.
    @Test func smallWindowStaysAboveTheDock() {
        let full = CGRect(x: 100, y: 80, width: 600, height: 420)
        let shrunk = WindowPlacement.shrunk(full, to: CGSize(width: 240, height: 500), in: screen)
        #expect(shrunk == CGRect(x: 100, y: 80, width: 240, height: 500))
    }

    @Test func smallWindowIsNoHigherThanTheScreen() {
        let full = CGRect(x: 100, y: 150, width: 1000, height: 700)
        let shrunk = WindowPlacement.shrunk(full, to: CGSize(width: 240, height: 2000), in: screen)
        #expect(shrunk == CGRect(x: 100, y: 80, width: 240, height: 800))
    }

    @Test func smallWindowComesBackFromTheScreensSides() {
        let left = CGRect(x: -500, y: 150, width: 1000, height: 700)
        #expect(WindowPlacement.shrunk(left, to: small, in: screen).minX == 0)
        let right = CGRect(x: 1300, y: 150, width: 1000, height: 700)
        #expect(WindowPlacement.shrunk(right, to: small, in: screen).maxX == 1400)
    }

    @Test func restoresTheFrameItHad() {
        // Partly off the screen, and across two: the user put it there and can drag it.
        for x in [100.0, -800, 1290, 1000] {
            let full = CGRect(x: x, y: 150, width: 1000, height: 700)
            #expect(WindowPlacement.restored(full, in: [screen, second]) == full)
        }
    }

    @Test func comesBackWhenItsDisplayIsGone() {
        // 5 points are still on the first screen: not enough to drag it by.
        let across = CGRect(x: 1395, y: 150, width: 1000, height: 700)
        #expect(WindowPlacement.restored(across, in: [screen, second]) == across)
        #expect(
            WindowPlacement.restored(across, in: [screen]) == CGRect(x: 400, y: 150, width: 1000, height: 700))
        let large = CGRect(x: 1500, y: 0, width: 1800, height: 1000)
        #expect(WindowPlacement.restored(large, in: [screen]) == screen)
    }

    /// The lower part being on a screen does not help: the title bar is what moves a window.
    @Test func bringsBackATitleBarAboveTheScreen() {
        let high = CGRect(x: 100, y: 500, width: 1000, height: 700)
        #expect(
            WindowPlacement.restored(high, in: [screen]) == CGRect(x: 100, y: 180, width: 1000, height: 700))
    }

    @Test func staysWhereItIsWithoutAScreen() {
        let full = CGRect(x: 100, y: 150, width: 1000, height: 700)
        #expect(WindowPlacement.restored(full, in: []) == full)
    }
}
