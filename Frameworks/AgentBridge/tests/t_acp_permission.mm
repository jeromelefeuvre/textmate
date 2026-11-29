#import "../src/AcpPermissionSupport.h"

void test_acp_permission_diff_extracts_one_edit ()
{
	NSDictionary* call = @{ @"kind": @"edit", @"content": @[ @{ @"type": @"diff", @"path": @"/tmp/a", @"oldText": @"a", @"newText": @"b" } ] };
	OAK_ASSERT(AcpPermissionDiff(call) != nil);
}

void test_acp_permission_reconstructs_exact_replacement ()
{
	NSDictionary* diff = @{ @"oldText": @"old", @"newText": @"new" };
	OAK_ASSERT([AcpPermissionProposedContents(@"before old after", diff, nil) isEqualToString:@"before new after"]);
}

void test_acp_permission_rejects_ambiguous_replacement ()
{
	NSDictionary* diff = @{ @"oldText": @"x", @"newText": @"y" };
	NSString* error = nil;
	OAK_ASSERT(AcpPermissionProposedContents(@"x x", diff, &error) == nil);
}

void test_acp_permission_new_file_uses_new_text ()
{
	NSDictionary* diff = @{ @"path": @"/tmp/a", @"newText": @"contents" };
	OAK_ASSERT([AcpPermissionProposedContents(@"", diff, nil) isEqualToString:@"contents"]);
}

void test_acp_permission_chooses_once_then_always ()
{
	NSArray* options = @[ @{ @"optionId": @"always", @"kind": @"allow_always" }, @{ @"optionId": @"once", @"kind": @"allow_once" } ];
	OAK_ASSERT([AcpPermissionOptionForOutcome(options, YES) isEqualToString:@"once"]);
}

void test_acp_permission_uses_one_file_review_only ()
{
	NSDictionary* call = @{ @"kind": @"edit", @"content": @[ @{ @"type": @"diff" }, @{ @"type": @"diff" } ] };
	OAK_ASSERT(AcpPermissionDiff(call) == nil);
}
