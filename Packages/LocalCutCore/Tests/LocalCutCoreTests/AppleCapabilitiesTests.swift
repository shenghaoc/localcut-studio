import Testing
import LocalCutCore

@Test("Apple capability snapshot reports the host's memory")
func capabilitiesCurrentSane() {
    #expect(Capabilities.current.unifiedMemoryBytes > 0)
}
