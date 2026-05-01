import Testing
@testable import QBTSwift

struct TransferFormattersTests {
    @Test func progressFormatsAsWholePercent() {
        #expect(TransferFormatters.progress(0.742) == "74%")
    }

    @Test func ratioFormatsWithTwoFractionDigits() {
        #expect(TransferFormatters.ratio(1.234) == "1.23")
    }

    @Test func unknownEtaUsesInfinityLabel() {
        #expect(TransferFormatters.eta(nil) == "Infinity")
    }
}
