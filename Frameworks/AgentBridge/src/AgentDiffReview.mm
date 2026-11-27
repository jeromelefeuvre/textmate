#import "AgentDiffReview.h"
#import "AgentEditorContext.h"
#import <settings/settings.h>
#import <ns/ns.h>
#include "agent_diff.h"

// ======================
// = Side-by-side panes =
// ======================

namespace
{
	enum class tint { none, removed, added, filler };

	NSColor* ColorForTint (tint t, CGFloat alpha)
	{
		switch(t)
		{
			case tint::removed: return [NSColor.systemRedColor colorWithAlphaComponent:alpha];
			case tint::added:   return [NSColor.systemGreenColor colorWithAlphaComponent:alpha];
			case tint::filler:  return [NSColor.secondaryLabelColor colorWithAlphaComponent:alpha * 0.5];
			case tint::none:    return nil;
		}
		return nil;
	}

	NSString* DisplayLine (std::string const& line)
	{
		// A carriage return would start a new visual line and break the row
		// alignment between both panes.
		std::string res = line;
		if(!res.empty() && res.back() == '\r')
			res.pop_back();
		return to_ns(res) ?: @"";
	}
}

// One pane. Rows never wrap, so row N is line fragment N in both panes, and
// the full-width row background is painted behind the text.
@interface AgentDiffTextView : NSTextView
{
@public
	std::vector<NSUInteger> rowStarts; // character index of each row
	std::vector<tint> rowTints;
}
@end

@implementation AgentDiffTextView
- (void)drawViewBackgroundInRect:(NSRect)aRect
{
	[super drawViewBackgroundInRect:aRect];
	if(rowStarts.empty())
		return;

	NSLayoutManager* layoutManager = self.layoutManager;
	NSRange glyphRange = [layoutManager glyphRangeForBoundingRect:aRect inTextContainer:self.textContainer];
	NSPoint origin = self.textContainerOrigin;
	[layoutManager enumerateLineFragmentsForGlyphRange:glyphRange usingBlock:^(NSRect rect, NSRect usedRect, NSTextContainer* container, NSRange lineGlyphRange, BOOL* stop){
		NSUInteger charIndex = [layoutManager characterIndexForGlyphAtIndex:lineGlyphRange.location];
		auto it = std::upper_bound(rowStarts.begin(), rowStarts.end(), charIndex);
		size_t row = it == rowStarts.begin() ? 0 : (it - rowStarts.begin()) - 1;
		if(NSColor* color = ColorForTint(rowTints[row], 0.14))
		{
			[color set];
			NSRectFillUsingOperation(NSMakeRect(NSMinX(self.bounds), NSMinY(rect) + origin.y, NSWidth(self.bounds), NSHeight(rect)), NSCompositingOperationSourceOver);
		}
	}];
}
@end

// ==================
// = AgentDiffReview =
// ==================

@interface AgentDiffReview () <NSWindowDelegate>
{
	agent_diff::result_t _diff;
	NSUInteger _currentChange;
	BOOL _syncingScroll;
}
@property (nonatomic, readwrite) NSString* path;
@property (nonatomic, readwrite) NSString* title;
@property (nonatomic) NSString* originalContents;
@property (nonatomic) NSString* proposedContents;
@property (nonatomic, weak) AgentEditorContext* context;
@property (nonatomic) NSWindow* window;
@property (nonatomic) AgentDiffTextView* originalView;
@property (nonatomic) AgentDiffTextView* proposedView;
@property (nonatomic) NSTextField* changeLabel;
@property (nonatomic) NSButton* previousButton;
@property (nonatomic) NSButton* nextButton;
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

- (void)dealloc
{
	[NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)show
{
	if(!_window)
	{
		[self createWindow];
		[self goToChange:0];
	}
	[_window orderFrontRegardless];
	[_window makeKeyWindow];
}

// ==========
// = Layout =
// ==========

- (NSFont*)editorFont
{
	settings_t const settings = settings_for_path(to_s(_path));
	NSString* name = to_ns(settings.get(kSettingsFontNameKey, NULL_STR));
	CGFloat size   = settings.get(kSettingsFontSizeKey, 12);
	NSFont* font   = name ? [NSFont fontWithName:name size:size] : nil;
	return font ?: [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
}

- (AgentDiffTextView*)paneForOriginalSide:(BOOL)isOriginal font:(NSFont*)font
{
	std::vector<std::string> const& lines = isOriginal ? _diff.original_lines : _diff.proposed_lines;
	int digits = (int)std::to_string(std::max<size_t>(lines.size(), 1)).size();

	NSDictionary* textAttrs   = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.textColor };
	NSDictionary* gutterAttrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.tertiaryLabelColor };

	// TextKit 1 from the start: the row tints and change navigation use the
	// layout manager, and touching it on a TextKit 2 view switches it over
	// mid-draw, which leaves the pane blank.
	AgentDiffTextView* view = [[AgentDiffTextView alloc] initUsingTextLayoutManager:NO];
	view.frame = NSMakeRect(0, 0, 400, 400);
	NSMutableAttributedString* text = [NSMutableAttributedString new];
	for(size_t i = 0; i < _diff.rows.size(); ++i)
	{
		agent_diff::row_t const& row = _diff.rows[i];
		ssize_t line = isOriginal ? row.original_line : row.proposed_line;

		tint t = tint::none;
		if(line == -1)
			t = tint::filler;
		else if(row.type == agent_diff::kind::changed || row.type == (isOriginal ? agent_diff::kind::removed : agent_diff::kind::added))
			t = isOriginal ? tint::removed : tint::added;

		view->rowStarts.push_back(text.length);
		view->rowTints.push_back(t);

		NSString* gutter = line == -1 ? [@"" stringByPaddingToLength:digits withString:@" " startingAtIndex:0] : [NSString stringWithFormat:@"%*zd", digits, line + 1];
		[text appendAttributedString:[[NSAttributedString alloc] initWithString:[gutter stringByAppendingString:@"  "] attributes:gutterAttrs]];

		if(line != -1)
		{
			NSUInteger lineStart = text.length;
			[text appendAttributedString:[[NSAttributedString alloc] initWithString:DisplayLine(lines[line]) attributes:textAttrs]];

			// Word-level emphasis inside a changed line.
			if(row.type == agent_diff::kind::changed)
			{
				std::string const& lhs = _diff.original_lines[row.original_line];
				std::string const& rhs = _diff.proposed_lines[row.proposed_line];
				auto spans = agent_diff::changed_spans(lhs, rhs);
				std::string const& mine = isOriginal ? lhs : rhs;
				agent_diff::span_t span = isOriginal ? spans.first : spans.second;
				NSUInteger from = to_ns(mine.substr(0, span.begin)).length;
				NSUInteger len  = to_ns(mine.substr(span.begin, span.end - span.begin)).length;
				if(len && lineStart + from + len <= text.length)
					[text addAttribute:NSBackgroundColorAttributeName value:ColorForTint(t, 0.35) range:NSMakeRange(lineStart + from, len)];
			}
		}
		if(i + 1 < _diff.rows.size())
			[text appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:textAttrs]];
	}

	view.editable                          = NO;
	view.selectable                        = YES;
	view.richText                          = NO;
	view.textContainerInset                = NSMakeSize(4, 6);
	view.horizontallyResizable             = YES;
	view.verticallyResizable               = YES;
	view.maxSize                           = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
	view.autoresizingMask                  = NSViewWidthSizable;
	view.textContainer.widthTracksTextView = NO;
	view.textContainer.containerSize       = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
	view.textContainer.lineFragmentPadding = 4;
	[view.textStorage setAttributedString:text];
	view.minSize = NSMakeSize(0, 0);
	[view sizeToFit];
	view.selectedRange = NSMakeRange(0, 0); // the caret would otherwise sit at the end and pull the view there
	return view;
}

- (NSScrollView*)scrollViewFor:(NSTextView*)textView
{
	NSScrollView* scrollView = [NSScrollView new];
	scrollView.hasVerticalScroller   = YES;
	scrollView.hasHorizontalScroller = YES;
	scrollView.autohidesScrollers    = YES;
	scrollView.borderType            = NSNoBorder;
	scrollView.documentView          = textView;
	scrollView.contentView.postsBoundsChangedNotifications = YES;
	[NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clipViewBoundsDidChange:) name:NSViewBoundsDidChangeNotification object:scrollView.contentView];
	return scrollView;
}

- (NSView*)column:(NSString*)heading scrollView:(NSScrollView*)scrollView
{
	NSTextField* label = [NSTextField labelWithString:heading];
	label.font      = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightMedium];
	label.textColor = NSColor.secondaryLabelColor;

	NSStackView* stack = [NSStackView stackViewWithViews:@[ label, scrollView ]];
	stack.orientation = NSUserInterfaceLayoutOrientationVertical;
	stack.alignment   = NSLayoutAttributeLeading;
	stack.spacing     = 4;
	stack.edgeInsets  = NSEdgeInsetsMake(0, 0, 0, 0);
	[scrollView.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
	[label setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
	return stack;
}

- (NSView*)bannerWithText:(NSString*)message
{
	NSTextField* label = [NSTextField wrappingLabelWithString:message];
	label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];

	NSImageView* icon = [NSImageView imageViewWithImage:[NSImage imageWithSystemSymbolName:@"exclamationmark.triangle.fill" accessibilityDescription:nil]];
	icon.contentTintColor = NSColor.systemOrangeColor;

	NSStackView* stack = [NSStackView stackViewWithViews:@[ icon, label ]];
	stack.alignment  = NSLayoutAttributeFirstBaseline;
	stack.edgeInsets = NSEdgeInsetsMake(6, 8, 6, 8);
	stack.wantsLayer = YES;
	stack.layer.cornerRadius    = 6;
	stack.layer.backgroundColor = [NSColor.systemOrangeColor colorWithAlphaComponent:0.15].CGColor;
	return stack;
}

- (void)createWindow
{
	_diff = agent_diff::diff(to_s(_originalContents), to_s(_proposedContents));
	NSFont* font = [self editorFont];
	self.originalView = [self paneForOriginalSide:YES font:font];
	self.proposedView = [self paneForOriginalSide:NO font:font];

	BOOL isNewFile = ![NSFileManager.defaultManager fileExistsAtPath:_path];

	// Header: path and size of the change.
	NSTextField* pathLabel = [NSTextField labelWithString:[_path stringByAbbreviatingWithTildeInPath]];
	pathLabel.font          = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
	pathLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
	[pathLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

	NSMutableAttributedString* stats = [NSMutableAttributedString new];
	NSFont* statsFont = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
	[stats appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"−%zu ", _diff.lines_removed] attributes:@{ NSFontAttributeName: statsFont, NSForegroundColorAttributeName: NSColor.systemRedColor }]];
	[stats appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"+%zu", _diff.lines_added] attributes:@{ NSFontAttributeName: statsFont, NSForegroundColorAttributeName: NSColor.systemGreenColor }]];
	NSTextField* statsLabel = [NSTextField labelWithAttributedString:stats];

	NSStackView* header = [NSStackView stackViewWithViews:@[ pathLabel, statsLabel ]];
	header.distribution = NSStackViewDistributionFill;

	NSMutableArray* topViews = [NSMutableArray arrayWithObject:header];
	if([_context hasUnsavedChangesAtPath:_path])
		[topViews addObject:[self bannerWithText:[NSString stringWithFormat:@"%@ is open in TextMate with unsaved changes. This edit was made against the version on disk; if you accept it, TextMate will ask which version to keep.", _path.lastPathComponent]]];
	else if(_diff.change_starts.empty())
		[topViews addObject:[self bannerWithText:@"The proposed contents are identical to the file on disk."]];

	NSStackView* top = [NSStackView stackViewWithViews:topViews];
	top.orientation = NSUserInterfaceLayoutOrientationVertical;
	top.alignment   = NSLayoutAttributeLeading;
	for(NSView* view in topViews)
		[view.widthAnchor constraintEqualToAnchor:top.widthAnchor].active = YES;

	// Both panes.
	NSSplitView* split = [NSSplitView new];
	split.vertical     = YES;
	split.dividerStyle = NSSplitViewDividerStyleThin;
	[split addArrangedSubview:[self column:(isNewFile ? @"New file" : @"On disk") scrollView:[self scrollViewFor:self.originalView]]];
	[split addArrangedSubview:[self column:[NSString stringWithFormat:@"Proposed by %@", _title] scrollView:[self scrollViewFor:self.proposedView]]];

	// Bottom bar: change navigation, then the decision.
	self.previousButton = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.up" accessibilityDescription:@"Previous change"] target:self action:@selector(previousChange:)];
	self.nextButton     = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:@"Next change"] target:self action:@selector(nextChange:)];
	self.previousButton.toolTip = @"Previous change (⌥⌘↑)";
	self.nextButton.toolTip     = @"Next change (⌥⌘↓)";
	self.previousButton.keyEquivalent = [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey];
	self.nextButton.keyEquivalent     = [NSString stringWithFormat:@"%C", (unichar)NSDownArrowFunctionKey];
	self.previousButton.keyEquivalentModifierMask = self.nextButton.keyEquivalentModifierMask = NSEventModifierFlagOption|NSEventModifierFlagCommand;
	self.changeLabel = [NSTextField labelWithString:@""];
	self.changeLabel.textColor = NSColor.secondaryLabelColor;

	NSButton* reject = [NSButton buttonWithTitle:@"Reject" target:self action:@selector(reject:)];
	NSButton* accept = [NSButton buttonWithTitle:@"Accept" target:self action:@selector(accept:)];
	reject.keyEquivalent = @"\e";
	accept.keyEquivalent = @"\r";

	NSStackView* bottom = [NSStackView stackViewWithViews:@[ self.previousButton, self.nextButton, self.changeLabel ]];
	[bottom addView:reject inGravity:NSStackViewGravityTrailing];
	[bottom addView:accept inGravity:NSStackViewGravityTrailing];

	NSStackView* content = [NSStackView stackViewWithViews:@[ top, split, bottom ]];
	content.orientation = NSUserInterfaceLayoutOrientationVertical;
	content.alignment   = NSLayoutAttributeLeading;
	content.spacing     = 10;
	content.edgeInsets  = NSEdgeInsetsMake(12, 12, 12, 12);
	for(NSView* view in @[ top, split, bottom ])
		[view.widthAnchor constraintEqualToAnchor:content.widthAnchor constant:-24].active = YES;
	[split setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
	[split.heightAnchor constraintGreaterThanOrEqualToConstant:200].active = YES;

	NSRect frame = NSMakeRect(0, 0, 1000, 640);
	if(NSWindow* parent = _context.window)
	{
		NSRect inset = NSInsetRect(parent.frame, 40, 40);
		if(NSWidth(inset) >= 700 && NSHeight(inset) >= 420)
			frame = inset;
	}

	_window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:NO];
	_window.title              = [NSString stringWithFormat:@"%@ — %@", _title, _path.lastPathComponent];
	_window.releasedWhenClosed = NO;
	_window.delegate           = self;
	_window.contentMinSize     = NSMakeSize(640, 360);
	_window.contentView        = content;
	[_window setFrame:[_window frameRectForContentRect:frame] display:NO];
	if(!_context.window || NSEqualRects(frame, NSMakeRect(0, 0, 1000, 640)))
		[_window center];

	[split setPosition:NSWidth(frame) / 2 ofDividerAtIndex:0];
}

// ==============
// = Navigation =
// ==============

- (void)clipViewBoundsDidChange:(NSNotification*)aNotification
{
	if(_syncingScroll)
		return;
	_syncingScroll = YES;
	NSClipView* source = aNotification.object;
	NSClipView* other  = source == self.originalView.enclosingScrollView.contentView ? self.proposedView.enclosingScrollView.contentView : self.originalView.enclosingScrollView.contentView;
	// Only the vertical position is shared: the panes have different widths,
	// and an x offset valid for one can hide the other's text entirely.
	[other scrollToPoint:NSMakePoint(other.bounds.origin.x, source.bounds.origin.y)];
	[other.enclosingScrollView reflectScrolledClipView:other];
	_syncingScroll = NO;
}

- (void)goToChange:(NSUInteger)index
{
	NSUInteger count = _diff.change_starts.size();
	self.previousButton.enabled = count && index > 0;
	self.nextButton.enabled     = count && index + 1 < count;
	if(count == 0)
	{
		self.changeLabel.stringValue = @"No changes";
		return;
	}

	_currentChange = index;
	self.changeLabel.stringValue = [NSString stringWithFormat:@"Change %lu of %lu", index + 1, count];

	// Put the change a few rows below the top so it reads with some context.
	size_t row = _diff.change_starts[index];
	size_t anchorRow = row > 3 ? row - 3 : 0;
	NSLayoutManager* layoutManager = self.originalView.layoutManager;
	[layoutManager ensureLayoutForTextContainer:self.originalView.textContainer];
	NSUInteger glyph = [layoutManager glyphIndexForCharacterAtIndex:self.originalView->rowStarts[anchorRow]];
	NSRect lineRect = [layoutManager lineFragmentRectForGlyphAtIndex:glyph effectiveRange:nullptr];
	NSClipView* clipView = self.originalView.enclosingScrollView.contentView;
	for(NSTextView* view in @[ self.originalView, self.proposedView ])
	{
		NSClipView* clip = view.enclosingScrollView.contentView;
		[clip scrollToPoint:NSMakePoint(0, clip == clipView ? NSMinY(lineRect) : clip.bounds.origin.y)];
		[view.enclosingScrollView reflectScrolledClipView:clip];
	}
}

- (void)previousChange:(id)sender { if(_currentChange > 0) [self goToChange:_currentChange - 1]; }
- (void)nextChange:(id)sender     { if(_currentChange + 1 < _diff.change_starts.size()) [self goToChange:_currentChange + 1]; }

// ============
// = Decision =
// ============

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
