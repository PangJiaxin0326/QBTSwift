import Testing
@testable import QBTSwift

struct SettingsStoreTests {
    @Test func typedValuesCanBeSetAndRead() async {
        let settingsStore = SettingsStore()

        await settingsStore.set("Downloads", forKey: "profile.name")
        await settingsStore.set(true, forKey: "network.proxy.enabled")
        await settingsStore.set(12, forKey: "queue.maximumActive")
        await settingsStore.set(1.5, forKey: "speed.ratioLimit")

        #expect(await settingsStore.string(forKey: "profile.name") == "Downloads")
        #expect(await settingsStore.bool(forKey: "network.proxy.enabled") == true)
        #expect(await settingsStore.int(forKey: "queue.maximumActive") == 12)
        #expect(await settingsStore.double(forKey: "speed.ratioLimit") == 1.5)
    }

    @Test func typedReadsDoNotCoerceDifferentValueKinds() async {
        let settingsStore = SettingsStore()

        await settingsStore.set("12", forKey: "queue.maximumActive")

        #expect(await settingsStore.string(forKey: "queue.maximumActive") == "12")
        #expect(await settingsStore.int(forKey: "queue.maximumActive") == nil)
    }

    @Test func removeClearsValueAndMarksStoreDirtyWhenKeyExists() async {
        let settingsStore = SettingsStore(values: ["profile.name": .string("Downloads")])

        #expect(await settingsStore.isDirty == false)

        await settingsStore.removeValue(forKey: "profile.name")

        #expect(await settingsStore.string(forKey: "profile.name") == nil)
        #expect(await settingsStore.isDirty)
    }

    @Test func missingRemoveDoesNotMarkStoreDirty() async {
        let settingsStore = SettingsStore()

        await settingsStore.removeValue(forKey: "missing")

        #expect(await settingsStore.isDirty == false)
    }

    @Test func settingChangedValuesMarksDirtyAndSaveClearsDirtyState() async {
        let settingsStore = SettingsStore()

        #expect(await settingsStore.isDirty == false)

        await settingsStore.set(false, forKey: "network.proxy.enabled")

        #expect(await settingsStore.isDirty)
        #expect(await settingsStore.dirtyKeyCount == 1)

        await settingsStore.save()

        #expect(await settingsStore.isDirty == false)
        #expect(await settingsStore.dirtyKeyCount == 0)
    }

    @Test func settingSameValueDoesNotMarkStoreDirty() async {
        let settingsStore = SettingsStore(values: ["profile.name": .string("Downloads")])

        await settingsStore.set("Downloads", forKey: "profile.name")

        #expect(await settingsStore.isDirty == false)
    }
}
