plugins { id("com.android.asset-pack") }
assetPack {
    packName.set("toolchain_opencode")
    dynamicDelivery { deliveryType.set("on-demand") }
}