#import "AgentDiffReview.h"
#import "AgentEditorContext.h"

static NSString* UnifiedDiff (NSString* path, NSString* original, NSString* proposed)
{
	NSString* dir = NSTemporaryDirectory();
	NSString* oldPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"agent-original-%@", NSUUID.UUID.UUIDString]];
	NSString* newPath = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"agent-proposed-%@", NSUUID.UUID.UUIDString]];
	[original ?: @"" writeToFile:oldPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
	[proposed ?: @"" writeToFile:newPath atomically:NO encoding:NSUTF8StringEncoding error:nil];

	NSTask* task = [NSTask new];
	task.executableURL  = [NSURL fileURLWithPath:@"/usr/bin/diff"];
	task.arguments      = @[ @"-u", @"--label", path, @"--label", [path stringByAppendingString:@" (proposed)"], oldPath, newPath ];
	NSPipe* pipe        = [NSPipe pipe];
	task.standardOutput = pipe;

	NSString* res = @"";
	if([task launchAndReturnError:nil])
	{
		NSData* data = [pipe.fileHandleForReading readDataToEndOfFile];
		[task waitUntilExit];
		res = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
	}
	unlink(oldPath.fileSystemRepresentation);
	unlink(newPath.fileSystemRepresentation);
	return res.length ? res : @"(no changes)";
}

@interface AgentDiffReview () <NSWindowDelegate>
@property (nonatomic, readwrite) NSString* path;
@property (nonatomic, readwrite) NSString* title;
@property (nonatomic) NSString* originalContents;
@property (nonatomic) NSString* proposedContents;
@property (nonatomic, weak) AgentEditorContext* context;
@property (nonatomic) NSWindow* window;
@end

@implementation AgentDiffReview
- (instancetype)initWithPath:(NSString*)path originalContents:(NSString*)original proposedContents:(NSString*)proposed title:(NSString*)title context:(AgentEditorContext*)context
{
	if(self = [super init])
	{
		_path             = path;
		_title            = title;
		_originalContents = original ?: @"";
		_proposedContents = proposed ?: @"";
		_context          = context;
	}
	return self;
}

- (void)show
{
	if(!_window)
		[self createWindow];
	[_window orderFrontRegardless];
}

- (void)createWindow
{
	NSFont* font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
	NSMutableAttributedString* text = [NSMutableAttributedString new];
	for(NSString* line in [UnifiedDiff(_path, _originalContents, _proposedContents) componentsSeparatedByString:@"\n"])
	{
		NSColor* color = NSColor.textColor;
		if([line hasPrefix:@"+++"] || [line hasPrefix:@"---"])
			color = NSColor.secondaryLabelColor;
		else if([line hasPrefix:@"+"])
			color = NSColor.systemGreenColor;
		else if([line hasPrefix:@"-"])
			color = NSColor.systemRedColor;
		else if([line hasPrefix:@"@@"])
			color = NSColor.systemBlueColor;
		[text appendAttributedString:[[NSAttributedString alloc] initWithString:[line stringByAppendingString:@"\n"] attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color }]];
	}

	_window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 760, 520) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
	_window.title              = [NSString stringWithFormat:@"%@ — %@", _title, _path.lastPathComponent];
	_window.releasedWhenClosed = NO;
	_window.delegate           = self;

	NSScrollView* scrollView = [NSScrollView new];
	scrollView.hasVerticalScroller = YES;
	scrollView.translatesAutoresizingMaskIntoConstraints = NO;
	NSTextView* textView = [[NSTextView alloc] initWithFrame:NSZeroRect];
	textView.editable = NO;
	textView.autoresizingMask = NSViewWidthSizable;
	[textView.textStorage setAttributedString:text];
	scrollView.documentView = textView;

	NSButton* accept = [NSButton buttonWithTitle:@"Accept" target:self action:@selector(accept:)];
	NSButton* reject = [NSButton buttonWithTitle:@"Reject" target:self action:@selector(reject:)];
	accept.keyEquivalent = @"\r";
	reject.keyEquivalent = @"\e";
	NSStackView* buttons = [NSStackView stackViewWithViews:@[ reject, accept ]];
	buttons.translatesAutoresizingMaskIntoConstraints = NO;

	NSView* content = _window.contentView;
	[content addSubview:scrollView];
	[content addSubview:buttons];
	[NSLayoutConstraint activateConstraints:@[
		[scrollView.topAnchor constraintEqualToAnchor:content.topAnchor],
		[scrollView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
		[scrollView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
		[buttons.topAnchor constraintEqualToAnchor:scrollView.bottomAnchor constant:12],
		[buttons.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
		[buttons.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12],
	]];
	[_window center];
}

- (void)accept:(id)sender                       { [self finishWith:AgentDiffReviewAccepted]; }
- (void)reject:(id)sender                       { [self finishWith:AgentDiffReviewRejected]; }
- (void)dismiss                                 { [self finishWith:AgentDiffReviewDismissed]; }
- (void)windowWillClose:(NSNotification*)notif  { [self finishWith:AgentDiffReviewDismissed]; }

- (void)finishWith:(AgentDiffReviewOutcome)outcome
{
	_window.delegate = nil;
	[_window orderOut:nil];
	if(auto block = self.completion)
	{
		self.completion = nil;
		block(outcome);
	}
}
@end
