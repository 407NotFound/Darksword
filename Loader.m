#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <sys/types.h>
#import <sys/sysctl.h>
#import <string.h>
#import <strings.h>
#import <stdlib.h>
#import <stdarg.h>
#import <unistd.h>

@interface RemoteCall : NSObject
- (instancetype)initWithProcess:(NSString *)process useMigFilterBypass:(BOOL)useMigFilterBypass;
- (NSUInteger)doRemoteCallStableWithTimeout:(int)timeout
                               functionName:(char *)name
                            functionPointer:(void *)ptr
                                     args:(uint64_t *)args
                                 argCount:(NSUInteger)argCount;
- (BOOL)remote_write:(uint64_t)dst string:(const char *)str;
@property(nonatomic) NSString *lastError;
@end

typedef uint64_t (*remote_alloc_str_fn)(RemoteCall *proc, const char *str);
typedef int (*proc_listallpids_fn)(pid_t *buffer, int buffersize);
typedef int (*proc_name_fn)(int pid, void *buffer, uint32_t buffersize);

static IMP g_originalInjectTapped = NULL;
static BOOL g_started = NO;

static void loaderLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[LoadZenin] %@", msg);
    NSString *logPath = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:@"LoadZenin.log"];
    NSString *line = [NSString stringWithFormat:@"%@\n", msg];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
    if (!fh) {
        [[NSFileManager defaultManager] createFileAtPath:logPath contents:nil attributes:nil];
        fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
    }
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
}

static void showLoaderAlert(NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *root = nil;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    if (window.isKeyWindow && window.rootViewController) {
                        root = window.rootViewController;
                        break;
                    }
                }
            }
            if (root) break;
        }
        if (!root) root = [UIApplication sharedApplication].keyWindow.rootViewController;
        if (!root) return;
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
        [root presentViewController:alert animated:YES completion:nil];
    });
}

static uintptr_t mainImageBase(void) {
    const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(0);
    return (uintptr_t)header;
}

static remote_alloc_str_fn getRemoteAllocStr(void) {
    remote_alloc_str_fn fn = (remote_alloc_str_fn)dlsym(RTLD_DEFAULT, "remote_alloc_str");
    if (fn) return fn;
    /* chams: _remote_alloc_str at 0x1000250a0, main image base 0x100000000 */
    uintptr_t base = mainImageBase();
    if (base) return (remote_alloc_str_fn)(base + 0x250a0);
    return NULL;
}

static NSString *findGameProcessName(void) {
    proc_listallpids_fn listFn = (proc_listallpids_fn)dlsym(RTLD_DEFAULT, "proc_listallpids");
    proc_name_fn nameFn = (proc_name_fn)dlsym(RTLD_DEFAULT, "proc_name");
    if (!listFn || !nameFn) return @"Standoff2";
    int bytes = listFn(NULL, 0);
    if (bytes <= 0) return @"Standoff2";
    int capacity = bytes / (int)sizeof(pid_t) + 32;
    pid_t *pids = (pid_t *)calloc((size_t)capacity, sizeof(pid_t));
    if (!pids) return @"Standoff2";
    int count = listFn(pids, capacity * (int)sizeof(pid_t));
    NSString *found = nil;
    if (count > 0) {
        for (int i = 0; i < count; i++) {
            char name[256];
            memset(name, 0, sizeof(name));
            if (nameFn(pids[i], name, sizeof(name)) <= 0) continue;
            NSString *nameString = [NSString stringWithUTF8String:name];
            if (nameString && [nameString rangeOfString:@"standoff" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                found = nameString;
                break;
            }
        }
    }
    free(pids);
    return found ?: @"Standoff2";
}

static id lsApplicationWorkspace(void) {
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    SEL sel = sel_registerName("defaultWorkspace");
    if (!cls || ![cls respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, sel);
}

static id standoff2Proxy(void) {
    id ws = lsApplicationWorkspace();
    SEL sel = sel_registerName("applicationForBundleIdentifier:");
    if (!ws || ![ws respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(ws, sel, @"com.axlebolt.standoff2");
}

static NSString *standoff2ContainerPath(const char *selectorName) {
    id proxy = standoff2Proxy();
    if (!proxy) return nil;
    SEL sel = sel_registerName(selectorName);
    if (![proxy respondsToSelector:sel]) return nil;
    id url = ((id (*)(id, SEL))objc_msgSend)(proxy, sel);
    if ([url isKindOfClass:[NSURL class]]) return ((NSURL *)url).path;
    if ([url isKindOfClass:[NSString class]]) return (NSString *)url;
    return nil;
}

static NSString *findBundleFile(NSString *fileName) {
    NSString *bundle = [[NSBundle mainBundle] bundlePath];
    NSArray<NSString *> *direct = @[
        [bundle stringByAppendingPathComponent:fileName],
        [bundle stringByAppendingPathComponent:[@"Frameworks" stringByAppendingPathComponent:fileName]],
        [bundle stringByAppendingPathComponent:[@"Bundle" stringByAppendingPathComponent:fileName]]
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in direct) {
        if ([fm fileExistsAtPath:p]) return p;
    }
    for (NSString *p in [fm enumeratorAtPath:bundle]) {
        if ([p.lastPathComponent isEqualToString:fileName]) {
            NSString *full = [bundle stringByAppendingPathComponent:p];
            if ([fm fileExistsAtPath:full]) return full;
        }
    }
    return nil;
}

static NSString *copyDylibsToTargetDocuments(void) {
    NSString *dataPath = standoff2ContainerPath("dataContainerURL");
    if (!dataPath) dataPath = standoff2ContainerPath("bundleContainerURL");
    if (!dataPath) return nil;
    NSString *docs = [dataPath stringByAppendingPathComponent:@"Documents"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *err = nil;
    [fm createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:&err];
    if (err) {
        loaderLog(@"create target Documents failed: %@", err.localizedDescription);
        return nil;
    }
    for (NSString *name in @[@"libAppTelemetryBootstrap.dylib", @"libAppTelemetry.dylib"]) {
        NSString *src = findBundleFile(name);
        if (!src) {
            loaderLog(@"source dylib missing from chams bundle: %@", name);
            continue;
        }
        NSString *dst = [docs stringByAppendingPathComponent:name];
        if ([fm fileExistsAtPath:dst]) [fm removeItemAtPath:dst error:NULL];
        err = nil;
        if (![fm copyItemAtPath:src toPath:dst error:&err]) {
            loaderLog(@"copy %@ failed: %@", name, err.localizedDescription);
        } else {
            loaderLog(@"copied %@ -> %@", name, dst);
        }
    }
    return docs;
}

static NSArray<NSString *> *bootstrapCandidates(NSString *targetDocs) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *bundle = [[NSBundle mainBundle] bundlePath];
    NSArray<NSString *> *direct = @[
        [bundle stringByAppendingPathComponent:@"Frameworks/libAppTelemetryBootstrap.dylib"],
        [bundle stringByAppendingPathComponent:@"libAppTelemetryBootstrap.dylib"],
        [bundle stringByAppendingPathComponent:@"Bundle/libAppTelemetryBootstrap.dylib"]
    ];
    [paths addObjectsFromArray:direct];
    if (targetDocs) {
        [paths insertObject:[targetDocs stringByAppendingPathComponent:@"libAppTelemetryBootstrap.dylib"] atIndex:0];
    }
    NSString *frameworks = [[NSBundle mainBundle] privateFrameworksPath];
    if (frameworks) {
        NSString *p = [frameworks stringByAppendingPathComponent:@"libAppTelemetryBootstrap.dylib"];
        if (![paths containsObject:p]) [paths addObject:p];
    }
    /* Also enumerate the app bundle in case LCSign placed the dylibs elsewhere. */
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in [fm enumeratorAtPath:bundle]) {
        if ([p.lastPathComponent isEqualToString:@"libAppTelemetryBootstrap.dylib"]) {
            NSString *full = [bundle stringByAppendingPathComponent:p];
            if (![paths containsObject:full]) [paths addObject:full];
        }
    }
    return paths;
}

static BOOL launchStandoff2(void) {
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (!workspaceClass) return NO;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, sel_registerName("defaultWorkspace"));
    if (!workspace) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(workspace, sel_registerName("openApplicationWithBundleID:"), @"com.axlebolt.standoff2");
    return YES;
}

static void runInjection(void) {
    if (g_started) return;
    g_started = YES;

    Class remoteCallClass = NSClassFromString(@"RemoteCall");
    if (!remoteCallClass) {
        loaderLog(@"RemoteCall class not found");
        showLoaderAlert(@"LoadZenin", @"RemoteCall class not found");
        g_started = NO;
        return;
    }

    RemoteCall *rc = nil;
    NSString *processName = nil;
    for (int attempt = 0; attempt < 15; attempt++) {
        processName = findGameProcessName();
        loaderLog(@"target process attempt %d: %@", attempt + 1, processName);
        rc = [[remoteCallClass alloc] initWithProcess:processName useMigFilterBypass:YES];
        if (rc) break;
        sleep(1);
    }
    if (!rc) {
        loaderLog(@"RemoteCall init failed for %@", processName ?: @"Standoff2");
        showLoaderAlert(@"LoadZenin", [NSString stringWithFormat:@"Standoff2 not running / RemoteCall init failed (%@)", processName ?: @"Standoff2"]);
        g_started = NO;
        return;
    }
    loaderLog(@"RemoteCall init OK");

    remote_alloc_str_fn allocStr = getRemoteAllocStr();
    if (!allocStr) {
        loaderLog(@"remote_alloc_str not found");
        showLoaderAlert(@"LoadZenin", @"remote_alloc_str not found");
        g_started = NO;
        return;
    }

    void *dlopenPtr = dlsym(RTLD_DEFAULT, "dlopen");
    if (!dlopenPtr) {
        loaderLog(@"dlopen not found in current process");
        showLoaderAlert(@"LoadZenin", @"dlopen not found");
        g_started = NO;
        return;
    }

    NSString *targetDocs = copyDylibsToTargetDocuments();
    NSArray<NSString *> *paths = bootstrapCandidates(targetDocs);
    NSString *lastError = @"no candidate path";
    for (NSString *path in paths) {
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            continue;
        }
        uint64_t remotePath = allocStr(rc, path.UTF8String);
        if (!remotePath) {
            lastError = [NSString stringWithFormat:@"remote_alloc_str failed: %@", path];
            loaderLog(@"%@", lastError);
            continue;
        }
        uint64_t args[2] = { remotePath, (uint64_t)RTLD_NOW };
        uint64_t handle = [rc doRemoteCallStableWithTimeout:5000
                                                functionName:"dlopen"
                                             functionPointer:dlopenPtr
                                                      args:args
                                                  argCount:2];
        if (handle) {
            loaderLog(@"dlopen OK: %@ handle=0x%llx", path, handle);
            showLoaderAlert(@"LoadZenin", [NSString stringWithFormat:@"Loaded: %@\nhandle=0x%llx", path.lastPathComponent, handle]);
            return;
        }
        lastError = [NSString stringWithFormat:@"dlopen failed: %@ (%@)", path, rc.lastError ?: @"no error"];
        loaderLog(@"%@", lastError);
    }
    showLoaderAlert(@"LoadZenin", lastError ?: @"dlopen failed");
    g_started = NO;
}

static void scheduleInjectionAfterInject(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"LoadZenin" expirationHandler:^{}];
        launchStandoff2();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            runInjection();
        });
    });
}

static void hookInjectTapped(id self, SEL _cmd) {
    if (g_originalInjectTapped) {
        ((void (*)(id, SEL))g_originalInjectTapped)(self, _cmd);
    }
    scheduleInjectionAfterInject();
}

__attribute__((constructor)) static void loaderInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class vc = NSClassFromString(@"ViewController");
        SEL sel = sel_registerName("injectTapped");
        Method method = class_getInstanceMethod(vc, sel);
        if (method) {
            g_originalInjectTapped = method_setImplementation(method, (IMP)hookInjectTapped);
            loaderLog(@"hooked ViewController.injectTapped");
        } else {
            loaderLog(@"ViewModel injectTapped not found");
        }
    });
}
