import AppKit
import ApplicationServices
import XCTest
@testable import WindsifyMac

final class SpotlightMenuActivationTests: XCTestCase {
    private typealias Policy = SpotlightMenuSelectionPolicy
    private let valid = Policy.Metadata(owner: .spotlight, processIdentifier: 42,
        isMenuItem: true, identity: .systemTitle, supportsPress: true)

    private func select(_ candidates: [Policy.Candidate<String>], readable: Bool = true,
                        report: Policy.Report = .init()) -> Policy.Selection<String> {
        Policy.select(candidates, report: report, evidenceReadable: readable, sameElement: ==)
    }

    func testExactPublicIdentitiesAndNoSimilarOrContentMatches() {
        for identifier in ["com.apple.menuextra.spotlight", "com.apple.Spotlight", "Spotlight"] {
            XCTAssertEqual(Policy.identity(identifier: identifier, description: nil), .identifier)
        }
        for name in ["Spotlight", "聚焦"] {
            XCTAssertEqual(Policy.identity(identifier: nil, description: name), .systemDescription)
            XCTAssertEqual(Policy.identity(identifier: nil, description: nil, title: name), .systemTitle)
        }
        for name: String? in [nil, "", "spotlight", " Spotlight", "Spotlight ", "Spotlight results",
                              "Search Spotlight", "聚焦搜索", "Private search content"] {
            XCTAssertEqual(Policy.identity(identifier: name, description: name, title: name), .unmatched)
        }
    }

    func testIdentityReadsStopAtFirstMatchAndRetainOnlyTitleAvailability() {
        let byID = Policy.readIdentity(identifier: { "com.apple.menuextra.spotlight" },
            description: { XCTFail("Identifier match must not read description"); return nil },
            title: { XCTFail("Identifier match must not read title"); return nil })
        XCTAssertEqual(byID, .init(identity: .identifier))
        let byDescription = Policy.readIdentity(identifier: { nil }, description: { "聚焦" },
            title: { XCTFail("Description match must not read title"); return nil })
        XCTAssertEqual(byDescription, .init(identity: .systemDescription))
        for (title, identity, available): (String?, Policy.Identity, Int) in [
            ("Spotlight", .systemTitle, 1), ("聚焦", .systemTitle, 1),
            ("Unrecognized private label", .unmatched, 1), ("", .unmatched, 1), (nil, .unmatched, 0)
        ] {
            var reads: [String] = []
            let decoded = Policy.readIdentity(identifier: { reads.append("identifier"); return nil },
                description: { reads.append("description"); return nil },
                title: { reads.append("title"); return title })
            XCTAssertEqual(reads, ["identifier", "description", "title"])
            XCTAssertEqual(decoded, .init(identity: identity, titleProbes: 1, titlesAvailable: available))
        }
    }

    func testOnlyPublicMenuRolesCanIdentifySearch() {
        var counts = Policy.RoleCounts()
        for role in [kAXMenuBarItemRole, kAXButtonRole, kAXMenuButtonRole] {
            let decoded = Policy.ItemRole(role as String)
            XCTAssertTrue(decoded.canIdentifySearch)
            counts.record(decoded)
        }
        for role in [kAXGroupRole as String, kAXTextFieldRole as String, "Private custom role"] {
            let decoded = Policy.ItemRole(role)
            XCTAssertFalse(decoded.canIdentifySearch)
            counts.record(decoded)
        }
        XCTAssertEqual(counts, .init(menuBarItems: 1, buttons: 1, menuButtons: 1, groups: 1, other: 2))
    }

    func testDuplicateElementIsPressedOnceOnlyAfterRevalidationForEveryBuiltInOwner() {
        for owner in Policy.Owner.allCases {
            let metadata = Policy.Metadata(owner: owner, processIdentifier: 42, isMenuItem: true,
                                           identity: .systemTitle, supportsPress: true)
            let candidate = Policy.Candidate(element: "menu", metadata: metadata)
            let selection = select([candidate, candidate])
            XCTAssertEqual(selection.report.status, .ready)
            XCTAssertEqual(selection.report.matches, 1)
            XCTAssertFalse(selection.report.actionRequested)
            var operations: [String] = []
            let result = Policy.requestPress(selection, revalidate: { candidate in
                XCTAssertEqual(candidate.element, "menu")
                operations.append("revalidate")
                return metadata
            }, press: { element in
                XCTAssertEqual(element, "menu")
                operations.append("press")
                return .success
            })
            XCTAssertEqual(operations, ["revalidate", "press"])
            XCTAssertEqual(result.status, .actionRequested)
            XCTAssertTrue(result.actionRequested)
            XCTAssertEqual(result.owner, owner)
            XCTAssertEqual(result.identity, .systemTitle)
            XCTAssertNil(result.axError)
        }
    }

    func testMissingAmbiguousUnreadableAndUnsupportedTargetsNeverPress() {
        let candidate = Policy.Candidate(element: "first", metadata: valid)
        let unsupported = Policy.Metadata(owner: .spotlight, processIdentifier: 42, isMenuItem: true,
                                          identity: .identifier, supportsPress: false)
        let cases: [(Policy.Selection<String>, Policy.Status)] = [
            (select([]), .notFound),
            (select([candidate, .init(element: "second", metadata: valid)]), .ambiguous),
            (select([candidate], readable: false), .unreadable),
            (select([candidate], readable: false, report: .init(status: .budgetExceeded)), .budgetExceeded),
            (select([candidate], readable: false, report: .init(status: .childLimit)), .childLimit),
            (select([.init(element: "item", metadata: unsupported)]), .unsupportedAction)
        ]
        for (selection, expected) in cases {
            XCTAssertNil(selection.candidate)
            let result = Policy.requestPress(selection, revalidate: { _ in
                XCTFail("Refused evidence must not revalidate"); return self.valid
            }, press: { _ in XCTFail("Refused evidence must not press"); return .success })
            XCTAssertEqual(result.status, expected)
            XCTAssertFalse(result.actionRequested)
        }
    }

    func testInvalidIdentityEvidenceAndConflictingDuplicateRefuse() {
        for metadata in [
            Policy.Metadata(owner: nil, processIdentifier: 42, isMenuItem: true, identity: .identifier, supportsPress: true),
            .init(owner: .spotlight, processIdentifier: 0, isMenuItem: true, identity: .identifier, supportsPress: true),
            .init(owner: .spotlight, processIdentifier: 42, isMenuItem: false, identity: .identifier, supportsPress: true)
        ] {
            let result = select([.init(element: "menu", metadata: metadata)])
            XCTAssertEqual(result.report.status, .unreadable)
            XCTAssertNil(result.candidate)
        }
        let changed = Policy.Metadata(owner: .controlCenter, processIdentifier: 43, isMenuItem: true,
                                      identity: .systemTitle, supportsPress: true)
        let result = select([.init(element: "menu", metadata: valid), .init(element: "menu", metadata: changed)])
        XCTAssertEqual(result.report.status, .targetChanged)
        XCTAssertNil(result.candidate)
    }

    func testRevalidationRejectsMissingOrChangedTargetBeforePress() {
        let selection = select([.init(element: "menu", metadata: valid)])
        for metadata: Policy.Metadata? in [nil,
            .init(owner: .spotlight, processIdentifier: 43, isMenuItem: true, identity: .systemTitle, supportsPress: true),
            .init(owner: .controlCenter, processIdentifier: 42, isMenuItem: true, identity: .systemTitle, supportsPress: true),
            .init(owner: .spotlight, processIdentifier: 42, isMenuItem: false, identity: .systemTitle, supportsPress: true),
            .init(owner: .spotlight, processIdentifier: 42, isMenuItem: true, identity: .unmatched, supportsPress: true),
            .init(owner: .spotlight, processIdentifier: 42, isMenuItem: true, identity: .systemTitle, supportsPress: false)
        ] {
            let result = Policy.requestPress(selection, revalidate: { _ in metadata },
                press: { _ in XCTFail("Changed target must not press"); return .success })
            XCTAssertEqual(result.status, .targetChanged)
            XCTAssertFalse(result.actionRequested)
        }
    }

    func testActionFailureIsNotReportedAsSuccessfulActivation() {
        let selection = select([.init(element: "menu", metadata: valid)])
        let result = Policy.requestPress(selection, revalidate: { _ in self.valid }, press: { _ in .cannotComplete })
        XCTAssertEqual(result.status, .actionFailed)
        XCTAssertEqual(result.axError, .cannotComplete)
        XCTAssertTrue(result.actionRequested)
    }

    func testProductionEntryPointsRefuseTestHostBeforeReadingOrPressing() {
        XCTAssertTrue(InputRuntimeSafety.isTestHost)
        for report in [SystemSpotlightMenuActivation.inspect(), SystemSpotlightMenuActivation.requestPress()] {
            XCTAssertEqual(report, .init(status: .testHost))
        }
        XCTAssertEqual(SystemSpotlightMenuActivation.spotlightReadback(), .init(status: .testHost))
    }
}
