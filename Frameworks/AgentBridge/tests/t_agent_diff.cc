#include "../src/agent_diff.h"

using agent_diff::kind;

void test_split_lines ()
{
	OAK_ASSERT_EQ(agent_diff::split_lines("").size(), 0);
	OAK_ASSERT_EQ(agent_diff::split_lines("a").size(), 1);
	OAK_ASSERT_EQ(agent_diff::split_lines("a\n").size(), 1);
	OAK_ASSERT_EQ(agent_diff::split_lines("a\n\nb").size(), 3);
}

void test_identical ()
{
	auto r = agent_diff::diff("a\nb\n", "a\nb\n");
	OAK_ASSERT_EQ(r.rows.size(), 2);
	OAK_ASSERT(r.change_starts.empty());
	OAK_ASSERT(r.rows[0].type == kind::same && r.rows[1].type == kind::same);
}

void test_trailing_newline_only ()
{
	auto r = agent_diff::diff("a\nb", "a\nb\n");
	OAK_ASSERT(r.change_starts.empty());
	OAK_ASSERT_EQ(r.rows.size(), 2);
}

void test_addition ()
{
	auto r = agent_diff::diff("a\nb\n", "a\nNEW\nb\n");
	OAK_ASSERT_EQ(r.rows.size(), 3);
	OAK_ASSERT_EQ(r.change_starts.size(), 1);
	OAK_ASSERT_EQ(r.change_starts[0], 1);
	OAK_ASSERT(r.rows[1].type == kind::added);
	OAK_ASSERT_EQ(r.rows[1].original_line, -1);
	OAK_ASSERT_EQ(r.rows[1].proposed_line, 1);
	OAK_ASSERT_EQ(r.rows[2].original_line, 1);
	OAK_ASSERT_EQ(r.rows[2].proposed_line, 2);
	OAK_ASSERT_EQ(r.lines_added, 1);
	OAK_ASSERT_EQ(r.lines_removed, 0);
}

void test_deletion ()
{
	auto r = agent_diff::diff("a\nb\nc\n", "a\nc\n");
	OAK_ASSERT_EQ(r.rows.size(), 3);
	OAK_ASSERT(r.rows[1].type == kind::removed);
	OAK_ASSERT_EQ(r.rows[1].proposed_line, -1);
	OAK_ASSERT_EQ(r.lines_removed, 1);
}

void test_unbalanced_replace ()
{
	// Two lines become three: two changed rows, then one added row.
	auto r = agent_diff::diff("a\nx\ny\nz\n", "a\nX\nY\nW\nz\n");
	OAK_ASSERT_EQ(r.rows.size(), 5);
	OAK_ASSERT(r.rows[1].type == kind::changed);
	OAK_ASSERT(r.rows[2].type == kind::changed);
	OAK_ASSERT(r.rows[3].type == kind::added);
	OAK_ASSERT(r.rows[4].type == kind::same);
	OAK_ASSERT_EQ(r.rows[4].original_line, 3);
	OAK_ASSERT_EQ(r.rows[4].proposed_line, 4);
}

void test_two_changes ()
{
	auto r = agent_diff::diff("1\n2\n3\n4\n5\n6\n", "1\nTWO\n3\n4\nFIVE\n6\n");
	OAK_ASSERT_EQ(r.change_starts.size(), 2);
	OAK_ASSERT_EQ(r.change_starts[0], 1);
	OAK_ASSERT_EQ(r.change_starts[1], 4);
}

void test_new_file ()
{
	auto r = agent_diff::diff("", "a\nb\n");
	OAK_ASSERT_EQ(r.rows.size(), 2);
	OAK_ASSERT(r.rows[0].type == kind::added && r.rows[1].type == kind::added);
}

void test_changed_spans ()
{
	auto spans = agent_diff::changed_spans("let x = 1;", "let y = 1;");
	OAK_ASSERT_EQ(spans.first.begin, 4);
	OAK_ASSERT_EQ(spans.first.end, 5);
	OAK_ASSERT_EQ(spans.second.begin, 4);
	OAK_ASSERT_EQ(spans.second.end, 5);

	spans = agent_diff::changed_spans("abc", "abXc");
	OAK_ASSERT_EQ(spans.first.begin, 2);
	OAK_ASSERT_EQ(spans.first.end, 2);
	OAK_ASSERT_EQ(spans.second.begin, 2);
	OAK_ASSERT_EQ(spans.second.end, 3);
}

void test_changed_spans_utf8 ()
{
	// e-acute (C3 A9) and e-grave (C3 A8) share their lead byte; the span must cover the whole character.
	auto spans = agent_diff::changed_spans("caf\xC3\xA9", "caf\xC3\xA8");
	OAK_ASSERT_EQ(spans.first.begin, 3);
	OAK_ASSERT_EQ(spans.first.end, 5);
	OAK_ASSERT_EQ(spans.second.begin, 3);
	OAK_ASSERT_EQ(spans.second.end, 5);
}
