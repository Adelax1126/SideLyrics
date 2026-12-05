// Loaded into /usr/bin/perl (an Apple platform binary that is still allowed to talk to
// MediaRemote on macOS 15.4+). Streams now-playing changes as JSON lines on stdout and
// accepts playback commands (toggle / next / prev / play / pause) as lines on stdin.
#import <Foundation/Foundation.h>

typedef void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetPid)(dispatch_queue_t, void (^)(int));
typedef void (*MRGetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef Boolean (*MRSendCommand)(unsigned int, NSDictionary *);
typedef void (*MRRegister)(dispatch_queue_t);

static MRGetInfo getInfo;
static MRGetPid getPid;
static MRGetIsPlaying getIsPlaying;
static MRSendCommand sendCommand;
static NSString *lastLine;

static void emit(NSDictionary *obj) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingSortedKeys error:nil];
  NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  if (!line || [line isEqualToString:lastLine]) return;
  lastLine = line;
  // "now" is appended after the change check so that it never counts as a change by itself.
  printf("%s,\"now\":%.3f}\n", [line substringToIndex:line.length - 1].UTF8String, NSDate.date.timeIntervalSince1970);
  fflush(stdout);
}

static void poll(dispatch_queue_t q) {
  getPid(q, ^(int pid) {
    getIsPlaying(q, ^(Boolean playing) {
      getInfo(q, ^(NSDictionary *info) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        out[@"pid"] = @(pid);
        out[@"playing"] = @(playing ? YES : NO);
        NSDictionary *keys = @{
          @"title": @"kMRMediaRemoteNowPlayingInfoTitle",
          @"artist": @"kMRMediaRemoteNowPlayingInfoArtist",
          @"album": @"kMRMediaRemoteNowPlayingInfoAlbum",
          @"duration": @"kMRMediaRemoteNowPlayingInfoDuration",
          @"elapsed": @"kMRMediaRemoteNowPlayingInfoElapsedTime",
          @"rate": @"kMRMediaRemoteNowPlayingInfoPlaybackRate",
        };
        for (NSString *k in keys) {
          id v = info[keys[k]];
          if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSNumber.class]) out[k] = v;
        }
        NSDate *ts = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
        if ([ts isKindOfClass:NSDate.class]) out[@"timestamp"] = @(ts.timeIntervalSince1970);
        emit(out);
      });
    });
  });
}

static void handleCommand(NSString *cmd) {
  NSDictionary *map = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"prev": @5};
  NSNumber *code = map[cmd];
  if (code && sendCommand) sendCommand(code.unsignedIntValue, nil);
}

void np_run(void) {
  CFBundleRef bundle = CFBundleCreate(NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:@"/System/Library/PrivateFrameworks/MediaRemote.framework"]);
  if (!bundle) { fprintf(stderr, "npbridge: MediaRemote not found\n"); exit(2); }
  getInfo = CFBundleGetFunctionPointerForName(bundle, CFSTR("MRMediaRemoteGetNowPlayingInfo"));
  getPid = CFBundleGetFunctionPointerForName(bundle, CFSTR("MRMediaRemoteGetNowPlayingApplicationPID"));
  getIsPlaying = CFBundleGetFunctionPointerForName(bundle, CFSTR("MRMediaRemoteGetNowPlayingApplicationIsPlaying"));
  sendCommand = CFBundleGetFunctionPointerForName(bundle, CFSTR("MRMediaRemoteSendCommand"));
  if (!getInfo || !getPid || !getIsPlaying) { fprintf(stderr, "npbridge: MediaRemote symbols missing\n"); exit(2); }

  dispatch_queue_t q = dispatch_queue_create("npbridge", DISPATCH_QUEUE_SERIAL);
  // Change notifications give near-instant play/pause detection; the timer is the safety net.
  MRRegister registerForNotifications = CFBundleGetFunctionPointerForName(bundle, CFSTR("MRMediaRemoteRegisterForNowPlayingNotifications"));
  if (registerForNotifications) {
    registerForNotifications(q);
    for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                             @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"]) {
      [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
        dispatch_async(q, ^{ poll(q); });
      }];
    }
  }
  dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
  dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC, 50 * NSEC_PER_MSEC);
  dispatch_source_set_event_handler(timer, ^{ poll(q); });
  dispatch_resume(timer);

  // Commands arrive on stdin; EOF means the parent app is gone, so exit with it.
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    char buf[64];
    while (fgets(buf, sizeof buf, stdin)) {
      NSString *cmd = [[NSString stringWithUTF8String:buf] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      dispatch_async(q, ^{ handleCommand(cmd); });
    }
    exit(0);
  });
  dispatch_main();
}
