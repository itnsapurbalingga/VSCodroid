plugins { id("com.android.asset-pack") }
assetPack {
    packName.set("toolchain_bansos")
    dynamicDelivery { deliveryType.set("on-demand") }
}