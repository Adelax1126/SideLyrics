// Loaded into /usr/bin/perl (an Apple platform binary that is still allowed to talk to
// MediaRemote on macOS 15.4+). Streams the state of every app that has a now-playing session
// as JSON lines on stdout, and accepts playback commands as lines on stdin:
// "toggle|next|prev|play|pause [bundle id]".
//
// Every session is reported, not just the one the system currently treats as "now playing":
// when that app quits, the system does not hand the role back to another app that is still
// playing, so following only the system's choice would lose it.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void (*MRGetInfo)(dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetPid)(dispatch_queue_t, void (^)(int));
typedef void (*MRGetIsPlaying)(dispatch_queue_t, void (^)(Boolean));
typedef void (*MRGetClients)(dispatch_queue_t, void (^)(NSArray *));
typedef void (*MRGetInfoForClient)(id, id, int, dispatch_queue_t, void (^)(NSDictionary *));
typedef void (*MRGetStateForClient)(id, id, dispatch_queue_t, void (^)(unsigned int));
typedef Boolean (*MRSendCommand)(unsigned int, NSDictionary *);
typedef void (*MRSendCommandToApp)(unsigned int, NSDictionary *, void *, CFStringRef, unsigned int, dispatch_queue_t, void (^)(id, id));
typedef void *(*MRGetLocalOrigin)(void);
typedef void (*MRRegister)(dispatch_queue_t);

static MRGetInfo getInfo;
static MRGetPid getPid;
static MRGetIsPlaying getIsPlaying;
static MRGetClients getClients;
static MRGetInfoForClient getInfoForClient;
static MRGetStateForClient getStateForClient;
static MRSendCommand sendCommand;
static MRSendCommandToApp sendCommandToApp;
static MRGetLocalOrigin getLocalOrigin;
static NSString *lastLine;

static const unsigned int kPlaybackStatePlaying = 1;

static void emit(NSDictionary *obj) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:NSJSONWritingSortedKeys error:nil];
  NSString *line = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  if (!line || [line isEqualToString:lastLine]) return;
  lastLine = line;
  // "now" is appended after the change check so that it never counts as a change by itself.
  printf("%s,\"now\":%.3f}\n", [line substringToIndex:line.length - 1].UTF8String, NSDate.date.timeIntervalSince1970);
  fflush(stdout);
}

/// One session as the app sees it: who, whether it is playing, and its now-playing info.
static NSDictionary *session(NSString *bundle, NSNumber *pid, BOOL playing, NSDictionary *info) {
  NSMutableDictionary *out = [NSMutableDictionary dictionary];
  if (bundle) out[@"bundle"] = bundle;
  out[@"pid"] = pid ?: @0;
  out[@"playing"] = @(playing);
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
  return out;
}

// All callbacks arrive on the serial queue `q`, so the collected sessions need no locking.
static void poll(dispatch_queue_t q) {
  getPid(q, ^(int focus) {
    if (!getClients || !getInfoForClient || !getStateForClient) {
      // Older systems: only the system's now-playing app can be read.
      getIsPlaying(q, ^(Boolean playing) {
        getInfo(q, ^(NSDictionary *info) {
          emit(@{@"focus": @(focus), @"clients": focus > 0 ? @[session(nil, @(focus), playing, info)] : @[]});
        });
      });
      return;
    }
    getClients(q, ^(NSArray *clients) {
      NSMutableArray *sessions = [NSMutableArray array];
      dispatch_group_t group = dispatch_group_create();
      for (id client in clients) {
        NSString *bundle = [client valueForKey:@"bundleIdentifier"];
        NSNumber *pid = [client valueForKey:@"processIdentifier"];
        if (![bundle isKindOfClass:NSString.class]) continue;
        dispatch_group_enter(group);
        getStateForClient(client, nil, q, ^(unsigned int state) {
          getInfoForClient(client, nil, 0, q, ^(NSDictionary *info) {
            [sessions addObject:session(bundle, pid, state == kPlaybackStatePlaying, info)];
            dispatch_group_leave(group);
          });
        });
      }
      dispatch_group_notify(group, q, ^{
        [sessions sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [a[@"bundle"] compare:b[@"bundle"]]; }];
        emit(@{@"focus": @(focus), @"clients": sessions});
      });
    });
  });
}

static void handleCommand(NSString *line, dispatch_queue_t q) {
  NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
  NSNumber *code = @{@"play": @0, @"pause": @1, @"toggle": @2, @"next": @4, @"prev": @5}[parts.firstObject];
  if (!code) return;
  // Addressed to one app when given, so that it reaches the followed player even while
  // another app holds the system's now-playing role.
  if (parts.count > 1 && sendCommandToApp && getLocalOrigin) {
    sendCommandToApp(code.unsignedIntValue, nil, getLocalOrigin(), (__bridge CFStringRef)parts[1], 0, q, ^(id error, id statuses) {});
  } else if (sendCommand) {
    sendCommand(code.unsignedIntValue, nil);
  }
}

void np_run(void) {
  void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
  if (!mr) { fprintf(stderr, "npbridge: MediaRemote not found\n"); exit(2); }
  getInfo = dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
  getPid = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationPID");
  getIsPlaying = dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
  getClients = dlsym(mr, "MRMediaRemoteGetNowPlayingClients");
  getInfoForClient = dlsym(mr, "MRMediaRemoteGetNowPlayingInfoForClient");
  getStateForClient = dlsym(mr, "MRMediaRemoteGetPlaybackStateForClient");
  sendCommand = dlsym(mr, "MRMediaRemoteSendCommand");
  sendCommandToApp = dlsym(mr, "MRMediaRemoteSendCommandToApp");
  getLocalOrigin = dlsym(mr, "MRMediaRemoteGetLocalOrigin");
  if (!getInfo || !getPid || !getIsPlaying) { fprintf(stderr, "npbridge: MediaRemote symbols missing\n"); exit(2); }

  dispatch_queue_t q = dispatch_queue_create("npbridge", DISPATCH_QUEUE_SERIAL);
  // Change notifications give near-instant play/pause detection; the timer is the safety net.
  MRRegister registerForNotifications = dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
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
    char buf[256];
    while (fgets(buf, sizeof buf, stdin)) {
      NSString *line = [[NSString stringWithUTF8String:buf] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      dispatch_async(q, ^{ handleCommand(line, q); });
    }
    exit(0);
  });
  dispatch_main();
}
