import XCTest
@testable import Prizm

/// New items must land in the vault the user is currently looking at.
@MainActor
final class CreateItemDestinationTests: XCTestCase {

    private let shared = OrgCollection(id: "c1", organizationId: "org-1", name: "Shared")
    private let ops = OrgCollection(id: "c2", organizationId: "org-1", name: "Ops")
    private let other = OrgCollection(id: "c3", organizationId: "org-2", name: "Other")

    // MARK: - Destination resolution

    func testNoVaultFilter_usesPersonalVault() {
        XCTAssertEqual(resolve(.allVaults, .allItems), .personal(folderId: nil))
        XCTAssertEqual(resolve(.personal, .folder("f1")), .personal(folderId: "f1"))
    }

    func testOrganizationFilter_usesOrganization() {
        XCTAssertEqual(
            resolve(.organization("org-1"), .allItems),
            .organization(id: "org-1", collectionId: nil, folderId: nil)
        )
    }

    func testOrganizationFilter_keepsSelectedFolder() {
        XCTAssertEqual(
            resolve(.organization("org-1"), .folder("f1")),
            .organization(id: "org-1", collectionId: nil, folderId: "f1")
        )
    }

    func testOrganizationFilter_preselectsOnlyCollection() {
        XCTAssertEqual(
            resolve(.organization("org-2"), .allItems),
            .organization(id: "org-2", collectionId: "c3", folderId: nil)
        )
    }

    func testOrganizationSelectedInTree_usesOrganization() {
        XCTAssertEqual(
            resolve(.allVaults, .organization("org-1")),
            .organization(id: "org-1", collectionId: nil, folderId: nil)
        )
    }

    func testSelectedCollection_usesItsOrganization() {
        XCTAssertEqual(
            resolve(.allVaults, .collection("c2")),
            .organization(id: "org-1", collectionId: "c2", folderId: nil)
        )
    }

    // MARK: - Edit form

    func testOrganizationDraft_requiresCollection() {
        let sut = makeEditor(.organization(id: "org-1", collectionId: nil, folderId: "f1"))
        sut.draft.name = "Item"

        XCTAssertEqual(sut.draft.organizationId, "org-1")
        XCTAssertEqual(sut.draft.folderId, "f1")
        XCTAssertFalse(sut.canSave)
        XCTAssertNotNil(sut.collectionValidationError)

        sut.draft.collectionIds = ["c1"]
        XCTAssertTrue(sut.canSave)
        XCTAssertNil(sut.collectionValidationError)
    }

    func testPersonalDraft_doesNotRequireCollection() {
        let sut = makeEditor(.personal(folderId: nil))
        sut.draft.name = "Item"
        XCTAssertTrue(sut.canSave)
    }

    private func resolve(
        _ context: VaultNavigationContext,
        _ selection: SidebarSelection
    ) -> VaultItemDestination {
        VaultBrowserViewModel.createDestination(
            context: context, selection: selection, collections: [shared, ops, other]
        )
    }

    private func makeEditor(_ destination: VaultItemDestination) -> ItemEditViewModel {
        ItemEditViewModel(
            type: .login, useCase: StubCreateItem(), destination: destination,
            collections: [shared, ops, other]
        )
    }
}

private struct StubCreateItem: CreateVaultItemUseCase {
    func execute(draft: DraftVaultItem) async throws -> VaultItem { throw CancellationError() }
}
