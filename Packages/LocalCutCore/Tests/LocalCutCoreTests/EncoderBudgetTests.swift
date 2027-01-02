import Testing
import Foundation
@testable import LocalCutCore

@Suite("EncoderBudget")
struct EncoderBudgetTests {

    @Test("Acquiring beyond budget fails")
    func acquireBeyondBudget() async throws {
        let budget = EncoderBudget(maxConcurrent: 2)
        _ = try await budget.acquire(.export)
        _ = try await budget.acquire(.isoRecord)
        await #expect(throws: EncoderBudgetError.self) {
            try await budget.acquire(.programIso)
        }
        #expect(await budget.activeCount == 2)
    }

    @Test("Typed acquisition result preserves budget exhaustion details")
    func acquireResultPreservesError() async throws {
        let budget = EncoderBudget(maxConcurrent: 1)
        _ = try await budget.acquire(.export)

        let result = await budget.acquireResult(.programIso, count: 2)

        guard case .failure(.budgetExhausted(let requested, let available)) = result else {
            Issue.record("Expected typed budget-exhaustion result")
            return
        }
        #expect(requested == 2)
        #expect(available == 0)
    }

    @Test("Lease release is idempotent")
    func leaseReleaseIdempotent() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let lease = try await budget.acquire(.export)
        #expect(await budget.activeCount == 1)
        await lease.relinquish(budget: budget)
        #expect(await budget.activeCount == 0)
        // Double release should be a no-op.
        await lease.relinquish(budget: budget)
        #expect(await budget.activeCount == 0)
    }

    @Test("Count acquire returns correct number of leases")
    func countAcquire() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let leases = try await budget.acquire(.programIso, count: 3)
        #expect(leases.count == 3)
        #expect(await budget.activeCount == 3)
        #expect(await budget.availableCount == 1)
        await budget.releaseAll(leases)
        #expect(await budget.activeCount == 0)
    }

    @Test("Zero count returns empty array")
    func zeroCountReturnsEmpty() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let leases = try await budget.acquire(.export, count: 0)
        #expect(leases.isEmpty)
        #expect(await budget.activeCount == 0)
    }

    @Test("Ledger reflects active leases")
    func ledgerReflectsActive() async throws {
        let budget = EncoderBudget(maxConcurrent: 4)
        let lease = try await budget.acquire(.programIso)
        let ledger = await budget.ledger
        #expect(ledger.count == 1)
        #expect(ledger[0].consumer == .programIso)
        await budget.releaseAll([lease])
        let emptyLedger = await budget.ledger
        #expect(emptyLedger.isEmpty)
    }
}
