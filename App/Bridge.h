#ifdef __cplusplus
extern "C"
#endif
int signPackage(const char *folder,const char *key,const char *profile,const char *password);
#ifdef __cplusplus
extern "C"
#endif
int readProfile(const char *path, const char *output);

#ifdef __cplusplus
extern "C"
#endif
int checkIdentity(const char *key, const char *profile, const char *password);
