import Testing
@testable import QBTSwift

struct TransferFormattersTests {
    @Test func zeroByteCountUsesNumeral() {
        #expect(TransferFormatters.byteCount(0) == "0 KB")
        #expect(TransferFormatters.rate(0) == "0 KB/s")
    }

    @Test func byteCountAndRateClampNegativeValues() {
        #expect(TransferFormatters.byteCount(-1) == "0 KB")
        #expect(TransferFormatters.rate(-1_024) == "0 KB/s")
    }

    @Test func progressFormatsAsWholePercent() {
        #expect(TransferFormatters.progress(0.742) == "74%")
    }

    @Test func progressClampsMalformedValues() {
        #expect(TransferFormatters.progress(-0.25) == "0%")
        #expect(TransferFormatters.progress(1.25) == "100%")
        #expect(TransferFormatters.progress(.nan) == "0%")
    }

    @Test func ratioFormatsWithTwoFractionDigits() {
        #expect(TransferFormatters.ratio(1.234) == "1.23")
    }

    @Test func ratioClampsMalformedValues() {
        #expect(TransferFormatters.ratio(-1) == "0.00")
        #expect(TransferFormatters.ratio(.nan) == "0.00")
    }

    @Test func unknownEtaUsesInfinityLabel() {
        #expect(TransferFormatters.eta(nil) == "Infinity")
        #expect(TransferFormatters.eta(.infinity) == "Infinity")
        #expect(TransferFormatters.eta(.nan) == "Infinity")
    }
}
