// FineTuneTests/AccessibilityAskAtLaunchTests.swift
//
// When FineTune asks for Accessibility at launch. Only the decision is tested; the
// system dialog itself must never come up in a test run.

import Testing
@testable import FineTune

@Suite("Asking for Accessibility at launch")
struct AccessibilityAskAtLaunchTests {

    @Test("Media keys on, permission missing, never asked: ask")
    func asksOnce() {
        #expect(AccessibilityPermissionService.shouldAskAtLaunch(featureEnabled: true, isTrusted: false, askedBefore: false))
    }

    @Test("A user who was asked before is left alone")
    func doesNotAskAgain() {
        #expect(!AccessibilityPermissionService.shouldAskAtLaunch(featureEnabled: true, isTrusted: false, askedBefore: true))
    }

    @Test("With the permission in place there is nothing to ask")
    func trustedNeedsNoQuestion() {
        #expect(!AccessibilityPermissionService.shouldAskAtLaunch(featureEnabled: true, isTrusted: true, askedBefore: false))
    }

    @Test("With media keys switched off the permission is not needed")
    func featureOffNeedsNoPermission() {
        #expect(!AccessibilityPermissionService.shouldAskAtLaunch(featureEnabled: false, isTrusted: false, askedBefore: false))
    }
}
