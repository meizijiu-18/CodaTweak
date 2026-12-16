// CodaWidgetBridge: separate bridge plugin connecting Coda playback
// to the home-screen widget. Does NOT modify CodaTweak v1.36; it is
// loaded alongside it as its own dylib.
// Fixes vs the old in-tweak publish:
//  - reload via real WidgetKit WidgetCenter (Swift), not the
//    private WGWidgetCenter class lookup which likely never fired,
//    leaving the widget on its 120s timeline snapshot (stale song).
//  - no 0.9s throttle dropping track-change writes.
//  - true-song cache re-anchors on elapsed reset / duration /
//    album change, so a poisoned first/restore cache cannot stick.
//  - cover written to a per-track unique filename, so the widget
//    never shows the previous song's cover with new text.
//  - delayed republishes (+0.8s/+2.5s) catch late artwork loads.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <MediaPlayer/MediaPlayer.h>
#import <objc/runtime.h>

extern void CodaWidgetBridgeReload(void);
static NSString * const kGroup = @"group.a4cb01159be1f588.1";

static NSString *gTitle, *gArtist, *gAlbum, *gCoverName;
static double gDuration = 0, gPrevElapsed = -1, gLastPublish = 0;
static BOOL gPlaying = NO, gHasSong = NO;

static void Publish(NSDictionary *info, BOOL force) {
    if (!gHasSong) return;
    double now = [NSDate date].timeIntervalSince1970;
    if (!force && now - gLastPublish < 4.0) return;
    gLastPublish = now;
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:kGroup];
    if (!d) return;
    double elapsed = [info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue];
    double rate = [info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue];
    [d setObject:gTitle ?: @"" forKey:@"title"];
    [d setObject:gArtist ?: @"" forKey:@"artist"];
    [d setDouble:elapsed forKey:@"elapsed"];
    [d setDouble:gDuration forKey:@"duration"];
    [d setBool:rate > 0 forKey:@"playing"];
    [d setDouble:now forKey:@"stamp"];
    if (gCoverName) [d setObject:gCoverName forKey:@"coverName"];
    [d synchronize];
    CodaWidgetBridgeReload();
}

static void HandleWrite(NSDictionary *info) {
    if (![info isKindOfClass:[NSDictionary class]] || info.count == 0) return;
    NSString *title = info[MPMediaItemPropertyTitle];
    if (![title isKindOfClass:[NSString class]] || !title.length) return;
    NSString *artist = info[MPMediaItemPropertyArtist];
    if (![artist isKindOfClass:[NSString class]]) artist = nil;
    NSString *album = info[MPMediaItemPropertyAlbumTitle];
    if (![album isKindOfClass:[NSString class]]) album = nil;
    double duration = [info[MPNowPlayingInfoPropertyPlaybackDuration] doubleValue];
    double elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime]
        ? [info[MPNowPlayingInfoPropertyElapsedPlaybackTime] doubleValue] : -1;
    BOOL hasArt = info[MPMediaItemPropertyArtwork] != nil;
    BOOL rate = [info[MPNowPlayingInfoPropertyPlaybackRate] doubleValue] > 0;

    BOOL elapsedReset = (gPrevElapsed > 3.0 && elapsed >= 0 && elapsed < gPrevElapsed - 2.0);
    BOOL newTrack = NO;
    if (!gHasSong) newTrack = YES;
    else if (duration > 0 && gDuration > 0 && fabs(duration - gDuration) > 1.5) newTrack = YES;
    else if (album.length && gAlbum.length && ![album isEqualToString:gAlbum]) newTrack = YES;
    else if (elapsedReset && (![title isEqualToString:gTitle ?: @""] || elapsed <= 1.0)) newTrack = YES;
    else if (elapsed >= 0 && elapsed <= 1.0 && !hasArt &&
             ![title isEqualToString:gTitle ?: @""]) newTrack = YES;

    if (newTrack) {
        gTitle = title; gArtist = artist; gAlbum = album;
        if (duration > 0) gDuration = duration;
        gHasSong = YES; gCoverName = nil;
        Publish(info, YES);
        // Artwork often arrives after track start; republish to
        // pick it up and re-anchor text if first write was a lyric.
        for (NSNumber *delay in @[@0.8, @2.5]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                NSDictionary *cur = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
                if (cur) HandleWrite(cur);
                Publish(cur ?: info, YES);
            });
        }
    }
    // Cover: update whenever artwork present and (new track or no
    // cover yet); unique filename per song identity.
    MPMediaItemArtwork *art = info[MPMediaItemPropertyArtwork];
    if (art && gHasSong) {
        NSString *key = [NSString stringWithFormat:@"%@|%@|%.0f",
                         gTitle ?: @"", gArtist ?: @"", gDuration];
        NSString *name = [NSString stringWithFormat:@"cover-%lu.jpg",
                          (unsigned long)key.hash];
        if (![name isEqualToString:gCoverName]) {
            UIImage *img = [art imageWithSize:CGSizeMake(500, 500)];
            NSData *jpg = img ? UIImageJPEGRepresentation(img, 0.85) : nil;
            NSURL *dir = [[NSFileManager defaultManager]
                containerURLForSecurityApplicationGroupIdentifier:kGroup];
            if (jpg && dir &&
                [jpg writeToURL:[dir URLByAppendingPathComponent:name]
                     atomically:YES]) {
                gCoverName = name;
                Publish(info, YES);
            }
        }
    }
    if (rate != gPlaying) { gPlaying = rate; Publish(info, YES); }
    else Publish(info, NO);
    if (elapsed >= 0) gPrevElapsed = elapsed;
}

@interface MPNowPlayingInfoCenter (CodaWidgetBridge)
- (void)cwb_setNowPlayingInfo:(NSDictionary *)info;
@end
@implementation MPNowPlayingInfoCenter (CodaWidgetBridge)
- (void)cwb_setNowPlayingInfo:(NSDictionary *)info {
    [self cwb_setNowPlayingInfo:info];
    HandleWrite(info);
}
@end

__attribute__((constructor))
static void CodaWidgetBridgeInit(void) {
    @autoreleasepool {
        Class cls = [MPNowPlayingInfoCenter class];
        Method orig = class_getInstanceMethod(cls, @selector(setNowPlayingInfo:));
        Method repl = class_getInstanceMethod(cls, @selector(cwb_setNowPlayingInfo:));
        if (orig && repl) method_exchangeImplementations(orig, repl);
        // Seed from current info (song already playing at load).
        dispatch_async(dispatch_get_main_queue(), ^{
            NSDictionary *cur = [MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
            if (cur) HandleWrite(cur);
        });
    }
}

// ---- Widget tap play/pause command handling ----
// Widget intent writes commandStamp to App Group and posts a Darwin
// notification; bridge (in app process) toggles PlayerService via
// the same validated direct-call route CodaTweak uses (symbol
// lookup in Coda image, x20 self trampoline, metadata check).
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#include <string.h>
static uint32_t CWBImageIndex(void){
    static int idx=-1; if(idx>=0)return idx;
    for(uint32_t i=0;i<_dyld_image_count();i++){
        const char*n=_dyld_get_image_name(i); if(!n)continue;
        const char*b=strrchr(n,'/'); b=b?b+1:n;
        if(!strcmp(b,"CodaIOS")||strstr(n,"CodaIOS.app")){idx=i;return idx;}
    } idx=0; return 0;
}
static uintptr_t CWBLookup(const char*name){
    uint32_t idx=CWBImageIndex();
    const struct mach_header_64*h=(const void*)_dyld_get_image_header(idx);
    if(!h||h->magic!=MH_MAGIC_64)return 0;
    uintptr_t slide=(uintptr_t)_dyld_get_image_vmaddr_slide(idx);
    uintptr_t cur=(uintptr_t)(h+1); struct symtab_command*st=NULL;
    struct segment_command_64*segs[32]; int nseg=0;
    for(uint32_t i=0;i<h->ncmds;i++){struct load_command*lc=(void*)cur;
        if(lc->cmd==LC_SYMTAB)st=(void*)lc;
        if(lc->cmd==LC_SEGMENT_64&&nseg<32)segs[nseg++]=(void*)lc;
        cur+=lc->cmdsize;}
    if(!st)return 0;
    const struct nlist_64*syms=NULL; const char*strs=NULL;
    for(int i=0;i<nseg;i++){struct segment_command_64*s=segs[i];
        if(st->symoff>=s->fileoff&&st->symoff<s->fileoff+s->filesize)
            syms=(void*)(s->vmaddr+(st->symoff-s->fileoff)+slide);
        if(st->stroff>=s->fileoff&&st->stroff<s->fileoff+s->filesize)
            strs=(void*)(s->vmaddr+(st->stroff-s->fileoff)+slide);}
    if(!syms||!strs)return 0;
    for(uint32_t i=0;i<st->nsyms;i++){const struct nlist_64*nl=&syms[i];
        if(!nl->n_un.n_strx||nl->n_un.n_strx>=st->strsize||!nl->n_value||!nl->n_sect)continue;
        if(!strcmp(strs+nl->n_un.n_strx,name))return nl->n_value+slide;}
    return 0;
}
__asm__(".text\n.globl _CWBCallVoid\n.private_extern _CWBCallVoid\n"
"_CWBCallVoid:\n stp x20,x30,[sp,#-16]!\n mov x16,x0\n mov x20,x1\n mov x0,#0\n blr x16\n ldp x20,x30,[sp],#16\n ret\n");
extern void CWBCallVoid(uintptr_t fn,id self);
static void CWBToggle(void){
    uintptr_t storage=CWBLookup("_$s8CodaCore13PlayerServiceC6sharedACvpZ");
    uintptr_t toggle=CWBLookup("_$s8CodaCore13PlayerServiceC15togglePlayPauseyyF");
    uintptr_t meta=CWBLookup("_$s8CodaCore13PlayerServiceCMa");
    if(!storage||!toggle||!meta)return;
    void*raw=*(void**)storage; if(!raw||((uintptr_t)raw&0xF))return;
    void*expected=((void*(*)(long))meta)(0); if(!expected)return;
    if(*(void**)raw!=expected&&*(void**)((char*)raw+8)!=expected)return;
    CWBCallVoid(toggle,(__bridge id)raw);
}
static double gLastCommand=0;
static void CWBCommandCallback(CFNotificationCenterRef c,void*o,CFStringRef n,const void*obj,CFDictionaryRef info){
    dispatch_async(dispatch_get_main_queue(),^{
        NSUserDefaults*d=[[NSUserDefaults alloc]initWithSuiteName:kGroup];
        double stamp=[d doubleForKey:@"commandStamp"];
        if(stamp<=gLastCommand)return; gLastCommand=stamp;
        CWBToggle();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.6*NSEC_PER_SEC)),
            dispatch_get_main_queue(),^{
            NSDictionary*cur=[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo;
            if(cur)HandleWrite(cur); Publish(cur,YES);
        });
    });
}
__attribute__((constructor))
static void CWBCommandInit(void){
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
        NULL,CWBCommandCallback,CFSTR("coda.widget.toggle"),NULL,
        CFNotificationSuspensionBehaviorDeliverImmediately);
}
