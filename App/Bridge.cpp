#include "Bridge.h"
#include "bundle.h"
// A profile is an authorization envelope. Sign with the concrete App ID
// only when it is covered by that envelope. Never rewrite the profile.
static bool specializeIdentity(ZSignAsset& asset, const char *folder) {
    jvalue info, rights;
    if (!info.read_plist_from_file("%s/Info.plist", folder) ||
        !rights.read_plist(asset.m_strEntitleData)) return false;
    const string id = info["CFBundleIdentifier"].as_string();
    const string pattern = asset.m_strApplicationId;
    const size_t dot = pattern.find('.');
    if (id.empty() || dot == string::npos || dot == 0) return false;
    const string concrete = pattern.substr(0,dot + 1) + id;
    auto covers = [&](const string& group) {
        return group == concrete ||
            (group.size() > 2 && group.compare(group.size()-2,2,".*") == 0 &&
             concrete.size() >= group.size() &&
             concrete.compare(0,group.size()-1,group,0,group.size()-1) == 0);
    };
    if (!covers(pattern)) return true; // Explicit mismatch export keeps original grants.
    rights["application-identifier"] = concrete;
    if (rights.has("keychain-access-groups")) {
        auto& groups = rights["keychain-access-groups"];
        for (size_t i=0; i<groups.size(); ++i) {
            const string group = groups[i].as_string();
            if (covers(group)) groups[i] = concrete;
        }
    }
    asset.m_strEntitleData = rights.style_write_plist();
    return !asset.m_strEntitleData.empty();
}

int signPackage(const char *folder,const char *key,const char *profile,const char *password) {
    try {
        ZSignAsset asset;
        if (!asset.Init("",key,profile,"",password,false,false,false)) return 1;
        if (!specializeIdentity(asset,folder)) return 2;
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

int checkIdentity(const char *key, const char *profile, const char *password) {
    try {
        ZSignAsset asset;
        return asset.Init("",key,profile,"",password,false,false,false) ? 1 : 0;
    } catch (...) { return 0; }
}
