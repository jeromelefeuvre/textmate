#ifndef AGENT_DIFF_H_7RQ2KD4W
#define AGENT_DIFF_H_7RQ2KD4W

#include <string>
#include <vector>
#include <sys/types.h>

// Line diff laid out for a side-by-side view. Pure, no AppKit.
namespace agent_diff
{
	enum class kind { same, removed, added, changed };

	// One visual row. A side is -1 when it shows a filler line, so both
	// columns always have the same number of rows.
	struct row_t
	{
		kind type;
		ssize_t original_line; // zero-based
		ssize_t proposed_line; // zero-based
	};

	struct result_t
	{
		std::vector<std::string> original_lines;
		std::vector<std::string> proposed_lines;
		std::vector<row_t> rows;
		std::vector<size_t> change_starts; // index into rows of the first row of each change
		size_t lines_removed = 0;
		size_t lines_added   = 0;
	};

	// Lines without their newline; a trailing newline does not add a line.
	std::vector<std::string> split_lines (std::string const& text);

	// Histogram line diff (the algorithm git defaults to), via xdiff.
	result_t diff (std::string const& original, std::string const& proposed);

	// Differing middle of two lines, as [begin, end) offsets in each. Common
	// prefix and suffix are left out, never splitting a UTF-8 sequence.
	struct span_t { size_t begin, end; };
	std::pair<span_t, span_t> changed_spans (std::string const& lhs, std::string const& rhs);
}

#endif /* end of include guard: AGENT_DIFF_H_7RQ2KD4W */
