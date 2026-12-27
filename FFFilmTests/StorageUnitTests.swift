import Testing
@testable import FFFilm

struct StorageUnitTests {
    /// The same bytes must use a full 1024³ divisor, not just a GB/MB ratio.
    @Test func conversionAndThresholds() {
        #expect(StorageUnit.decimal.converted(decimalGB: 1000) == 1000)
        #expect(abs(StorageUnit.binary.converted(decimalGB: 1000) - 931.3225746154785) < 0.000001)
        #expect(DisplayFormat.compactStorage(1000).hasSuffix(" TB"))
        #expect(DisplayFormat.compactStorage(1000, unit: .binary).hasSuffix(" GiB"))
        #expect(DisplayFormat.compactStorage(1099.511627776, unit: .binary).hasSuffix(" TiB"))
        #expect(DisplayFormat.compactStorage(1.4625) == DisplayFormat.number(1.46, decimals: 2) + " GB")
        #expect(DisplayFormat.compactStorage(1.5 * 1.073741824, unit: .binary) == DisplayFormat.number(1.5) + " GiB")
        #expect(DisplayFormat.compactStorage(15.46) == DisplayFormat.number(15.5) + " GB")
        #expect(DisplayFormat.compactStorage(2) == "2 GB")
        #expect(DisplayFormat.proxyGigabytes(0.04) == DisplayFormat.number(0.04, decimals: 2))
        let byte = DisplayFormat.number(1e-9, decimals: 9)
        #expect(DisplayFormat.proxyGigabytes(1e-9) == byte)
        #expect(DisplayFormat.proxyGigabytes(1e-10) == "<" + byte)
    }

}
