import Testing

struct ProbeTrivialTests {
    @Test func triviallyTrue() {
        #expect(1 + 1 == 2)
    }
}
