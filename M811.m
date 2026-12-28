// SPDX-License-Identifier: GPL-3.0-or-later
// Native macOS implementation of the protocol documented by rhayannss/redragon-m811-linux.
// Protocol reference: upstream commit 7516468ba64ae83b1a4b32cf116ffc759cf24a66.
// This app deliberately supports only regular one-press bindings, not macros or firmware changes.
#import <Cocoa/Cocoa.h>
#import <IOKit/hid/IOHIDLib.h>
#import <IOKit/IOKitLib.h>
#include <unistd.h>
#include <string.h>

static NSString *const ErrorDomain=@"dev.dewolfe.M811";
static void Fail(NSString *s) { @throw [NSException exceptionWithName:@"M811Error" reason:s userInfo:nil]; }
static void Check(BOOL ok, NSString *s) { if(!ok) Fail(s); }
static void CheckIO(IOReturn r, NSString *op) { if(r) Fail([NSString stringWithFormat:@"%@ failed (0x%08x). Reconnect the receiver or cable and try Reload.",op,r]); }
static int Num(IOHIDDeviceRef d, CFStringRef key) {
    CFTypeRef v=IOHIDDeviceGetProperty(d,key); int n=-1;
    if(v && CFGetTypeID(v)==CFNumberGetTypeID()) CFNumberGetValue(v,kCFNumberIntType,&n);
    return n;
}
static int Interface(IOHIDDeviceRef d) {
    CFTypeRef v=IORegistryEntrySearchCFProperty(IOHIDDeviceGetService(d),kIOServicePlane,CFSTR("bInterfaceNumber"),kCFAllocatorDefault,kIORegistryIterateRecursively|kIORegistryIterateParents);
    int n=-1; if(v){if(CFGetTypeID(v)==CFNumberGetTypeID()) CFNumberGetValue(v,kCFNumberIntType,&n);CFRelease(v);}return n;
}
static NSData *Payload(NSData *d) { return [d subdataWithRange:NSMakeRange(8,d.length-8)]; }
static BOOL Same(NSData *a,NSData *b){return a.length==b.length && [Payload(a) isEqual:Payload(b)];}
static NSArray<NSNumber *> *Slots(void){return @[@8,@9,@10,@11,@12,@13,@14,@15,@4,@3,@5,@6];}
static NSArray<NSString *> *Names(void){return @[@"Side 1",@"Side 2",@"Side 3",@"Side 4",@"Side 5",@"Side 6",@"Side 7",@"Side 8",@"Rocker front",@"Rocker rear",@"DPI + button",@"DPI − button"];}
static uint32_t Code(uint8_t a,uint8_t b,uint8_t c,uint8_t d){return ((uint32_t)a<<24)|((uint32_t)b<<16)|((uint32_t)c<<8)|d;}
static uint32_t At(NSData *b,NSUInteger slot){const uint8_t *p=b.bytes;NSUInteger i=8+4*slot;return Code(p[i],p[i+1],p[i+2],p[i+3]);}
static void Put(NSMutableData *b,NSUInteger slot,uint32_t v){uint8_t *p=b.mutableBytes;NSUInteger i=8+4*slot;p[i]=v>>24;p[i+1]=v>>16;p[i+2]=v>>8;p[i+3]=v;}
static NSData *Packet(NSData *data,uint8_t cmd,uint8_t len){Check(data.length==8+len,@"Invalid block length.");NSMutableData *o=[NSMutableData dataWithLength:520];memcpy(o.mutableBytes,data.bytes,data.length);uint8_t *p=o.mutableBytes;p[0]=8;p[1]=cmd;p[3]=len;return o;}
static NSDictionary<NSNumber*,NSString*> *Keys(void){
    NSMutableDictionary *m=[NSMutableDictionary dictionary];for(int i=0;i<26;i++)m[@(4+i)]=[NSString stringWithFormat:@"%c",'A'+i];for(int i=0;i<10;i++)m[@(30+i)]=[NSString stringWithFormat:@"%c","1234567890"[i]];
    for(int i=0;i<12;i++){m[@(0x3a+i)]=[NSString stringWithFormat:@"F%d",i+1];m[@(0x68+i)]=[NSString stringWithFormat:@"F%d",i+13];}
    [m addEntriesFromDictionary:@{@0x28:@"Enter",@0x29:@"Escape",@0x2a:@"Backspace",@0x2b:@"Tab",@0x2c:@"Space",@0x2d:@"-",@0x2e:@"=",@0x2f:@"[",@0x30:@"]",@0x33:@";",@0x34:@"'",@0x36:@",",@0x37:@".",@0x38:@"/",@0x4a:@"Home",@0x4b:@"Page Up",@0x4c:@"Delete",@0x4d:@"End",@0x4e:@"Page Down",@0x4f:@"Right arrow",@0x50:@"Left arrow",@0x51:@"Down arrow",@0x52:@"Up arrow"}];return m;
}
static NSDictionary<NSNumber*,NSString*> *Special(void){return @{@(Code(0x11,4,0,0)):@"Middle click",@(Code(0x11,8,0,0)):@"Mouse back",@(Code(0x11,16,0,0)):@"Mouse forward",@(Code(0x41,1,0,0)):@"DPI +",@(Code(0x41,2,0,0)):@"DPI −",@(Code(0x41,0,0,0)):@"DPI cycle",@(Code(0x50,1,0,0)):@"Disabled",@(Code(0x50,2,0,0)):@"Toggle lighting"};}
static NSString *Describe(uint32_t v){
    NSString *s=Special()[@(v)]; if(s)return s;
    if(v>>24==0x21){unsigned mod=(v>>16)&255,key=(v>>8)&255;NSMutableString *x=[NSMutableString string];if(mod&1)[x appendString:@"Ctrl + "];if(mod&2)[x appendString:@"Shift + "];if(mod&4)[x appendString:@"Option + "];if(mod&8)[x appendString:@"Command + "];[x appendString:Keys()[@(key)]?:[NSString stringWithFormat:@"Key 0x%02x",key]];return x;}
    return [NSString stringWithFormat:@"Existing binding (%08x)",v];
}
@interface Mouse : NSObject
@property(nonatomic,assign) IOHIDDeviceRef device;
@property(nonatomic) int pid;
@property(nonatomic,copy) NSString *firmware;
@property(nonatomic) NSInteger battery;
-(instancetype)init;
-(NSData *)query:(uint8_t)cmd length:(NSUInteger)len;
-(NSDictionary *)snapshot;
-(void)writeBlock:(NSData *)block general:(BOOL)general;
@end
@implementation Mouse
-(instancetype)init {
    if(!(self=[super init]))return nil;
    IOHIDManagerRef m=IOHIDManagerCreate(NULL,kIOHIDOptionsTypeNone);
    int vendor=0x258a; CFNumberRef n=CFNumberCreate(NULL,kCFNumberIntType,&vendor);
    const void *k[]={CFSTR("VendorID")},*v[]={n};CFDictionaryRef dict=CFDictionaryCreate(NULL,k,v,1,&kCFTypeDictionaryKeyCallBacks,&kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(m,dict);CFRelease(dict);CFRelease(n);
    CFSetRef set=IOHIDManagerCopyDevices(m); int count=0;
    if(set){for(id item in (__bridge NSSet *)set){IOHIDDeviceRef d=(__bridge IOHIDDeviceRef)item;int p=Num(d,CFSTR("ProductID"));if((p==0x2e||p==0x2f)&&Interface(d)==1&&Num(d,CFSTR("MaxFeatureReportSize"))>=520){if(!_device){_device=(IOHIDDeviceRef)CFRetain(d);_pid=p;}count++;}}CFRelease(set);}
    CFRelease(m);Check(count==1,@"Connect exactly one M811 PRO by its USB cable or 2.4 GHz receiver (not Bluetooth).");
    CheckIO(IOHIDDeviceOpen(_device,kIOHIDOptionsTypeNone),@"Open mouse configuration interface");
    NSData *f=[self query:1 length:8];_firmware=[[NSString alloc] initWithData:[f subdataWithRange:NSMakeRange(2,4)] encoding:NSASCIIStringEncoding];
    _battery=-1;@try{NSData *s=[self query:0x90 length:8];const uint8_t *p=s.bytes;if(p[2]==0x11 && p[3]<=100)_battery=p[3];}@catch(NSException *e){}
    return self;
}
-(void)dealloc{if(_device){IOHIDDeviceClose(_device,kIOHIDOptionsTypeNone);CFRelease(_device);}}
-(NSData *)query:(uint8_t)cmd length:(NSUInteger)len{
    uint8_t q[8]={5,cmd}, b[520]={0};uint8_t id=len==8?5:8;CFIndex received=len==8?8:520;b[0]=id;
    CheckIO(IOHIDDeviceSetReport(_device,kIOHIDReportTypeFeature,5,q,8),@"Read request");usleep(45000);
    CheckIO(IOHIDDeviceGetReport(_device,kIOHIDReportTypeFeature,id,b,&received),@"Read response");
    Check(received>=(CFIndex)len&&b[0]==id&&b[1]==cmd,@"Unexpected response; no settings were written.");
    return [NSData dataWithBytes:b length:len];
}
-(NSDictionary *)snapshot{NSData *g=[self query:_pid==0x2f?0x21:0x11 length:154],*b=[self query:_pid==0x2f?0x22:0x12 length:88];return @{@"general":g,@"buttons":b,@"firmware":_firmware?:@"Unknown",@"pid":@(_pid)};}
-(void)writeBlock:(NSData *)block general:(BOOL)general{
    Check([_firmware isEqualToString:@"2911"],@"Writes are only enabled for verified firmware 2911.");
    uint8_t cmd=general?(_pid==0x2f?0x21:0x11):(_pid==0x2f?0x22:0x12);
    NSData *p=Packet(block,cmd,general?0x92:0x50);
    CheckIO(IOHIDDeviceSetReport(_device,kIOHIDReportTypeFeature,8,p.bytes,p.length),@"Write settings");usleep(45000);
    NSData *actual=[self query:cmd length:block.length];
    Check(Same(block,actual),@"Write readback did not match. Reload to inspect the mouse; a recovery backup was saved.");
}
@end

static BOOL EqualSnapshot(NSDictionary *a,NSDictionary*b){return [a[@"firmware"] isEqual:b[@"firmware"]]&&[a[@"pid"] isEqual:b[@"pid"]]&&Same(a[@"general"],b[@"general"])&&Same(a[@"buttons"],b[@"buttons"]);}
static NSString *Backup(NSDictionary *before,NSDictionary *after){
    NSURL *base=[[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *dir=[base URLByAppendingPathComponent:@"M811 Configurator/Backups" isDirectory:YES];NSError *error=nil;
    Check([[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error],error.localizedDescription);
    NSURL *file=[dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.plist",NSUUID.UUID.UUIDString]];
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"version":@1,@"before":before,@"after":after} format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    Check(data!=nil,error.localizedDescription);Check([data writeToURL:file options:NSDataWritingAtomic error:&error],error.localizedDescription);return file.path;
}
static void ValidateChange(NSDictionary *before,NSDictionary *after){
    NSData *b=before[@"buttons"],*a=after[@"buttons"],*g=before[@"general"],*h=after[@"general"];
    Check(b.length==88&&a.length==88&&g.length==154&&h.length==154,@"Invalid snapshot.");
    const uint8_t *x=b.bytes,*y=a.bytes,*z=g.bytes,*w=h.bytes;
    NSSet *slots=[NSSet setWithArray:Slots()];for(NSUInteger i=8;i<88;i++)if(![slots containsObject:@((i-8)/4)])Check(x[i]==y[i],@"A protected button or reserved slot would change.");
    for(NSUInteger i=8;i<154;i++)if(i!=10&&i!=11&&!(i>=13&&i<=22)&&i!=69&&i!=70&&i!=72&&i!=76)Check(z[i]==w[i],@"An undocumented general-settings byte would change.");
}
static NSTextField *Label(NSString *str,NSFont *font){NSTextField *f=[NSTextField labelWithString:str];f.font=font;return f;}
static void Place(NSView *root,NSView *child,CGFloat x,CGFloat y,CGFloat w,CGFloat h){child.frame=NSMakeRect(x,y,w,h);[root addSubview:child];}
static NSPopUpButton *Popup(void){return [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];}
static void AddChoice(NSPopUpButton *p,NSString *s,NSInteger tag){[p addItemWithTitle:s];p.lastItem.tag=tag;}
@interface Controller : NSObject<NSApplicationDelegate>
@property NSWindow *window;
@property NSTextField *status,*message,*dpi;
@property NSPopUpButton *polling,*effect,*brightness;
@property NSMutableArray<NSPopUpButton *> *bindings,*modifiers;
@property NSButton *apply,*undo;
@property NSDictionary *original,*lastBefore,*lastAfter;
@end
@implementation Controller
-(void)applicationDidFinishLaunching:(NSNotification *)note{
    (void)note;self.window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,820,680) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
    self.window.title=@"M811 Configurator";[self.window center];NSView *v=self.window.contentView;
    Place(v,Label(@"AATROX M811 PRO", [NSFont systemFontOfSize:26 weight:NSFontWeightSemibold]),24,624,780,36);
    self.status=Label(@"Connecting…",[NSFont systemFontOfSize:13]);Place(v,self.status,24,596,770,24);
    Place(v,Label(@"BUTTONS", [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]),24,565,400,23);
    self.bindings=[NSMutableArray array];self.modifiers=[NSMutableArray array];
    for(NSUInteger i=0;i<Slots().count;i++){
        CGFloat x=i<6?24:424,y=528-(i%6)*42;
        Place(v,Label(Names()[i],[NSFont systemFontOfSize:13]),x,y,104,25);
        NSPopUpButton *key=Popup(),*mod=Popup();[self.bindings addObject:key];[self.modifiers addObject:mod];
        Place(v,key,x+104,y,164,28);Place(v,mod,x+270,y,118,28);
        AddChoice(mod,@"No modifier",0);AddChoice(mod,@"Ctrl",1);AddChoice(mod,@"Shift",2);AddChoice(mod,@"Option",4);AddChoice(mod,@"Command",8);AddChoice(mod,@"Ctrl + Shift",3);AddChoice(mod,@"Shift + Option",6);AddChoice(mod,@"Ctrl + Option",5);AddChoice(mod,@"Cmd + Shift",10);AddChoice(mod,@"Cmd + Option",12);AddChoice(mod,@"Ctrl + Cmd",9);
    }
    NSBox *line=[[NSBox alloc] init];line.boxType=NSBoxSeparator;Place(v,line,24,274,772,1);
    Place(v,Label(@"SENSOR & LIGHTING",[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold]),24,241,772,24);
    Place(v,Label(@"DPI levels",[NSFont systemFontOfSize:13]),24,208,92,26);
    self.dpi=[[NSTextField alloc] init];self.dpi.placeholderString=@"800, 1600, 3200";Place(v,self.dpi,120,208,250,26);
    Place(v,Label(@"Polling",[NSFont systemFontOfSize:13]),424,208,90,26);
    self.polling=Popup();for(NSNumber *n in @[@125,@250,@500,@1000])AddChoice(self.polling,[NSString stringWithFormat:@"%@ Hz",n],n.integerValue);Place(v,self.polling,518,208,160,28);
    Place(v,Label(@"RGB effect",[NSFont systemFontOfSize:13]),24,167,92,26);
    self.effect=Popup();AddChoice(self.effect,@"Colorful streaming",1);AddChoice(self.effect,@"Steady",2);AddChoice(self.effect,@"Breathing",3);Place(v,self.effect,120,167,250,28);self.effect.target=self;self.effect.action=@selector(effectChanged:);
    Place(v,Label(@"Brightness",[NSFont systemFontOfSize:13]),424,167,90,26);
    self.brightness=Popup();for(int i=0;i<=4;i++)AddChoice(self.brightness,i==0?@"0 (minimum)": [NSString stringWithFormat:@"%d",i],i);Place(v,self.brightness,518,167,160,28);
    NSTextField *hint=[NSTextField wrappingLabelWithString:@"Only the active onboard profile is edited. Left/right click, wheel and the underside profile switch stay unchanged. ECO switch disables wireless RGB; brightness zero is the minimum, not a confirmed off mode."];hint.textColor=NSColor.secondaryLabelColor;hint.font=[NSFont systemFontOfSize:12];Place(v,hint,24,108,772,48);
    NSButton *reload=[NSButton buttonWithTitle:@"Reload from mouse" target:self action:@selector(reload:)];Place(v,reload,24,61,160,32);
    self.undo=[NSButton buttonWithTitle:@"Restore backup…" target:self action:@selector(restore:)];Place(v,self.undo,192,61,150,32);
    self.apply=[NSButton buttonWithTitle:@"Apply to mouse" target:self action:@selector(apply:)];self.apply.bezelStyle=NSBezelStyleRounded;Place(v,self.apply,620,61,176,32);
    self.message=[NSTextField wrappingLabelWithString:@""];self.message.font=[NSFont systemFontOfSize:12];Place(v,self.message,24,6,772,48);
    [self.window makeKeyAndOrderFront:nil];[NSApp activateIgnoringOtherApps:YES];[self reload:nil];
}
-(BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)s{(void)s;return YES;}
-(void)alert:(NSString *)title detail:(NSString *)detail {NSAlert *a=[NSAlert new];a.messageText=title;a.informativeText=detail?:@"Unknown error";[a runModal];}
-(void)loadSnapshot:(NSDictionary *)s{
    self.original=s;NSData *bd=s[@"buttons"],*gd=s[@"general"];const uint8_t *g=gd.bytes;
    for(NSUInteger i=0;i<Slots().count;i++){
        NSPopUpButton *p=self.bindings[i],*m=self.modifiers[i];[p removeAllItems];
        uint32_t current=At(bd,[Slots()[i] unsignedIntegerValue]);
        AddChoice(p,[NSString stringWithFormat:@"Keep: %@",Describe(current)],0);for(NSNumber *k in [Keys().allKeys sortedArrayUsingSelector:@selector(compare:)])AddChoice(p,Keys()[k],k.integerValue);
        for(NSNumber *key in [Special().allKeys sortedArrayUsingSelector:@selector(compare:)])AddChoice(p,Special()[key],key.longLongValue);
        [p selectItemAtIndex:0];[m selectItemWithTag:0];
    }
    unsigned count=g[11]&15;Check(count>=1&&count<=5,@"Unexpected DPI count; writes disabled.");
    NSMutableArray *levels=[NSMutableArray array];for(unsigned i=0;i<count;i++)[levels addObject:[NSString stringWithFormat:@"%d",((g[13+2*i]|g[14+2*i]<<8)+1)*50]];self.dpi.stringValue=[levels componentsJoinedByString:@", "];
    Check(g[10]>=1&&g[10]<=4&&g[69]>=1&&g[69]<=3,@"Unexpected polling or lighting mode; writes disabled.");
    [self.polling selectItemAtIndex:g[10]-1];[self.effect selectItemWithTag:g[69]];[self effectChanged:nil];
    self.apply.enabled=[s[@"firmware"] isEqual:@"2911"];
}
-(void)reload:(id)sender {
    (void)sender;self.apply.enabled=NO;self.undo.enabled=NO;self.original=nil;
    @try{Mouse *d=[Mouse new];NSDictionary *s=[d snapshot];[self loadSnapshot:s];self.status.stringValue=[NSString stringWithFormat:@"Connected · %@ · firmware %@ · %@",d.pid==0x2f?@"2.4 GHz receiver":@"USB cable",d.firmware,d.battery>=0?[NSString stringWithFormat:@"%ld%% battery",(long)d.battery]:@"battery unavailable"];self.undo.enabled=self.apply.enabled;self.message.stringValue=self.apply.enabled?@"Settings read from mouse. Nothing has been changed.":@"Firmware is unverified: read-only mode.";}
    @catch(NSException *e){self.status.stringValue=@"Mouse not available";self.message.stringValue=e.reason;self.apply.enabled=NO;self.undo.enabled=NO;}
}
-(void)effectChanged:(id)sender{
    (void)sender;if(!self.original)return;const uint8_t *g=[self.original[@"general"] bytes];NSInteger mode=self.effect.selectedTag;int i=(mode==1?70:mode==2?72:76),br=g[i]>>4;[self.brightness selectItemWithTag:MIN(4,br)];
}
-(NSDictionary *)desired{
    NSMutableData *b=[self.original[@"buttons"] mutableCopy],*gd=[self.original[@"general"] mutableCopy];uint8_t *g=gd.mutableBytes;
    for(NSUInteger i=0;i<Slots().count;i++){
        NSInteger choice=self.bindings[i].selectedTag,mod=self.modifiers[i].selectedTag;if(choice==0){Check(mod==0,@"Choose a key before adding a modifier.");continue;}
        uint32_t code;if(choice<256)code=Code(0x21,(uint8_t)mod,(uint8_t)choice,0);else{Check(mod==0,@"Modifiers apply only to keyboard keys.");code=(uint32_t)choice;}Put(b,[Slots()[i] unsignedIntegerValue],code);
    }
    NSArray *ls=[self.dpi.stringValue componentsSeparatedByString:@","];Check(ls.count>=1&&ls.count<=5,@"Enter one to five DPI levels, separated by commas.");
    NSMutableArray *values=[NSMutableArray array];for(NSString *s in ls){NSString *trim=[s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];NSScanner *sc=[NSScanner scannerWithString:trim];NSInteger d=0;Check([sc scanInteger:&d]&&sc.isAtEnd&&d>=50&&d<=26000&&d%50==0,@"DPI must be a multiple of 50 between 50 and 26000.");[values addObject:@(d)];}
    BOOL changed=(g[11]&15)!=values.count;for(NSUInteger i=0;i<values.count;i++)if(((g[13+2*i]|g[14+2*i]<<8)+1)*50!=[values[i] intValue])changed=YES;
    if(changed){unsigned active=g[11]>>4;if(active<1||active>values.count)active=1;g[11]=(active<<4)|values.count;for(NSUInteger i=0;i<5;i++){unsigned raw=i<values.count?[values[i] intValue]/50-1:0;g[13+2*i]=raw&255;g[14+2*i]=raw>>8;}}
    g[10]=(uint8_t)(self.polling.indexOfSelectedItem+1);g[69]=(uint8_t)self.effect.selectedTag;NSUInteger o=g[69]==1?70:g[69]==2?72:76;g[o]=(g[o]&15)|(self.brightness.selectedTag<<4);
    NSMutableDictionary *out=[self.original mutableCopy];out[@"general"]=gd;out[@"buttons"]=b;ValidateChange(self.original,out);return out;
}
-(void)commit:(NSDictionary *)after from:(NSDictionary *)before{
    Mouse *d=[Mouse new];NSDictionary *live=[d snapshot];Check(EqualSnapshot(live,before),@"The mouse or active profile changed since Reload. Reload and try again.");
    ValidateChange(before,after);if(EqualSnapshot(before,after)){self.message.stringValue=@"No changes to apply.";return;}
    NSString *file=Backup(before,after);self.message.stringValue=[NSString stringWithFormat:@"Backup saved: %@",file.lastPathComponent];
    if(!Same(before[@"general"],after[@"general"]))[d writeBlock:after[@"general"] general:YES];
    if(!Same(before[@"buttons"],after[@"buttons"]))[d writeBlock:after[@"buttons"] general:NO];
    NSDictionary *verified=[d snapshot];Check(EqualSnapshot(verified,after),@"Final readback differs from requested settings. The backup is available.");
    [self loadSnapshot:verified];self.message.stringValue=@"Applied and verified by reading back the mouse. Previous settings saved in Backups.";
}
-(void)apply:(id)sender {
    (void)sender;@try{Check(self.original!=nil,@"Reload the connected mouse first.");NSDictionary *desired=[self desired];[self commit:desired from:self.original];}
    @catch(NSException *e){[self alert:@"Could not apply settings" detail:e.reason];[self reload:nil];}
}
-(void)restore:(id)sender {
    (void)sender;NSOpenPanel *p=[NSOpenPanel openPanel];p.canChooseDirectories=NO;p.allowsMultipleSelection=NO;p.directoryURL=[[[[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject] URLByAppendingPathComponent:@"M811 Configurator/Backups"];
    p.allowedFileTypes=@[@"plist"];p.prompt=@"Restore";if([p runModal]!=NSModalResponseOK)return;
    @try{NSDictionary *file=[NSDictionary dictionaryWithContentsOfURL:p.URL];Check([file[@"version"] isEqual:@1]&&[file[@"before"] isKindOfClass:NSDictionary.class]&&[file[@"after"] isKindOfClass:NSDictionary.class],@"Not an M811 backup.");
        NSDictionary *from=file[@"before"],*to=file[@"after"];ValidateChange(from,to);
        Mouse *d=[Mouse new];NSDictionary *live=[d snapshot];Check([live[@"firmware"] isEqual:from[@"firmware"]]&&[live[@"pid"] isEqual:from[@"pid"]],@"Reconnect using the same connection mode and firmware.");
        for(NSString *key in @[@"general",@"buttons"])Check(Same(live[key],from[key])||Same(live[key],to[key]),@"Current profile does not match either side of this backup. Refusing to overwrite other settings.");
        NSAlert *a=[NSAlert new];a.messageText=@"Restore previous onboard settings?";a.informativeText=@"This only restores changes recorded in this backup. Make sure the intended onboard profile is selected.";[a addButtonWithTitle:@"Restore"];[a addButtonWithTitle:@"Cancel"];if([a runModal]!=NSAlertFirstButtonReturn)return;
        [self commit:from from:live];}
    @catch(NSException *e){[self alert:@"Could not restore" detail:e.reason];[self reload:nil];}
}
@end

static void SelfTest(void){
    NSMutableData *g=[NSMutableData dataWithLength:154],*b=[NSMutableData dataWithLength:88];uint8_t *gp=g.mutableBytes,*bp=b.mutableBytes;gp[0]=8;gp[1]=0x21;bp[0]=8;bp[1]=0x22;gp[69]=2;gp[72]=0x42;Put(b,0,Code(0x11,1,0,0));Put(b,1,Code(0x11,2,0,0));Put(b,7,Code(0x50,6,0,0));
    NSDictionary *before=@{@"general":g,@"buttons":b,@"pid":@47,@"firmware":@"2911"};NSMutableData *changed=[b mutableCopy];Put(changed,8,Code(0x21,2,0x3a,0));NSMutableData *light=[g mutableCopy];((uint8_t*)light.mutableBytes)[72]=2;NSDictionary *after=@{@"general":light,@"buttons":changed,@"pid":@47,@"firmware":@"2911"};
    ValidateChange(before,after);Check(At(changed,8)==0x21023a00,@"Shift F1 encode");Check(At(changed,0)==At(b,0),@"Left click preserved");Check(At(changed,7)==At(b,7),@"Profile preserved");NSData *p=Packet(changed,0x22,0x50);const uint8_t *q=p.bytes;Check(p.length==520&&q[0]==8&&q[1]==0x22&&q[3]==0x50&&q[519]==0,@"Packet encoding");Check(!EqualSnapshot(before,after),@"Change detected");
    Put(changed,0,Code(0x50,1,0,0));BOOL blocked=NO;@try{ValidateChange(before,after);}@catch(NSException *e){blocked=YES;}Check(blocked,@"Protected click change rejected");puts("PASS: encoding, report sizes, preserved slots, protected-button rejection, RGB change and snapshot comparison.");
}
int main(int argc,const char *argv[]){@autoreleasepool{
    @try{
        if(argc==2&&strcmp(argv[1],"--self-test")==0){SelfTest();return 0;}
        if(argc==2&&strcmp(argv[1],"--info")==0){Mouse *d=[Mouse new];NSDictionary *s=[d snapshot];const uint8_t *g=[s[@"general"] bytes];printf("M811 PRO %04x firmware %s, battery %ld%%, DPI levels %u, polling code %u, RGB effect %u\n",d.pid,d.firmware.UTF8String,(long)d.battery,g[11]&15,g[10],g[69]);for(NSUInteger i=0;i<Slots().count;i++)printf("%s: %s\n",[Names()[i] UTF8String],Describe(At(s[@"buttons"],[Slots()[i] unsignedIntegerValue])).UTF8String);return 0;}
        if(argc!=1){fprintf(stderr,"Usage: M811 [--info | --self-test]\n");return 2;}
        NSApplication *app=NSApplication.sharedApplication;[app setActivationPolicy:NSApplicationActivationPolicyRegular];Controller *c=[Controller new];app.delegate=c;
        NSMenu *menu=[NSMenu new];NSMenuItem *appItem=[NSMenuItem new];[menu addItem:appItem];NSMenu *sub=[NSMenu new];[sub addItemWithTitle:@"Quit M811 Configurator" action:@selector(terminate:) keyEquivalent:@"q"];appItem.submenu=sub;app.mainMenu=menu;[app run];
    }@catch(NSException *e){fprintf(stderr,"%s\n",e.reason.UTF8String);return 1;}
}return 0;}
