#include "Bridge.h"
#include "bundle.h"
int signPackage(const char *folder,const char *key,const char *profile,const char *password) {
    try {
        ZSignAsset asset;
        if (!asset.Init("",key,profile,"",password,false,false,false)) return 1;
        ZBundle bundle;
        return bundle.SignFolder(&asset,folder,"","","",{},{},true,false,false) ? 0 : 2;
    } catch (...) { return 3; }
}

int readProfile(const char *path, const char *output) {
    try {
        string raw, plist;
        return ZFile::ReadFile(path,raw) && ZSignAsset::GetCMSContent(raw,plist)
            && ZFile::WriteFile(output,plist);
    } catch (...) { return 0; }
}
