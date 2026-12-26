plugins { id("com.android.asset-pack") }
assetPack {
    packName.set("toolchain_powershell")
    dynamicDelivery { deliveryType.set("on-demand") }
}