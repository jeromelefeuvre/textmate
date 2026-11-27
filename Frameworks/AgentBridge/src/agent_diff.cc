#include "agent_diff.h"
#include <regex.h> // xdiff.h uses regex_t without including it
#include <xdiff/xdiff.h>
#include <algorithm>
#include <cstring>

namespace agent_diff
{
	std::vector<std::string> split_lines (std::string const& text)
	{
		std::vector<std::string> res;
		size_t from = 0;
		while(from < text.size())
		{
			size_t eol = text.find('\n', from);
			if(eol == std::string::npos)
				eol = text.size();
			res.emplace_back(text, from, eol - from);
			from = eol + 1;
		}
		return res;
	}

	namespace
	{
		struct hunk_t { size_t original_start, original_count, proposed_start, proposed_count; };

		int collect_hunk (long startA, long countA, long startB, long countB, void* priv)
		{
			static_cast<std::vector<hunk_t>*>(priv)->push_back({ (size_t)startA, (size_t)countA, (size_t)startB, (size_t)countB });
			return 0;
		}

		// xdiff reports a change of the last line when only one side ends with
		// a newline; compare whole lines instead.
		std::string with_trailing_newline (std::string str)
		{
			if(!str.empty() && str.back() != '\n')
				str.push_back('\n');
			return str;
		}
	}

	result_t diff (std::string const& original, std::string const& proposed)
	{
		result_t res;
		res.original_lines = split_lines(original);
		res.proposed_lines = split_lines(proposed);

		std::string a = with_trailing_newline(original), b = with_trailing_newline(proposed);
		mmfile_t mfA = { a.empty() ? nullptr : &a[0], (long)a.size() };
		mmfile_t mfB = { b.empty() ? nullptr : &b[0], (long)b.size() };

		xpparam_t xpp;
		memset(&xpp, 0, sizeof(xpp));
		xpp.flags = XDF_HISTOGRAM_DIFF;

		std::vector<hunk_t> hunks;
		xdemitconf_t xec;
		memset(&xec, 0, sizeof(xec));
		xec.hunk_func = &collect_hunk;

		xdemitcb_t ecb;
		memset(&ecb, 0, sizeof(ecb));
		ecb.priv = &hunks;

		xdl_diff(&mfA, &mfB, &xpp, &xec, &ecb);

		size_t i = 0, j = 0;
		auto emitSame = [&](size_t untilOriginal){
			while(i < untilOriginal && i < res.original_lines.size() && j < res.proposed_lines.size())
				res.rows.push_back({ kind::same, (ssize_t)i++, (ssize_t)j++ });
		};

		for(auto const& hunk : hunks)
		{
			emitSame(hunk.original_start);
			res.change_starts.push_back(res.rows.size());
			for(size_t k = 0; k < std::max(hunk.original_count, hunk.proposed_count); ++k)
			{
				bool hasOriginal = k < hunk.original_count, hasProposed = k < hunk.proposed_count;
				kind type = hasOriginal && hasProposed ? kind::changed : (hasOriginal ? kind::removed : kind::added);
				res.rows.push_back({ type, hasOriginal ? (ssize_t)(hunk.original_start + k) : -1, hasProposed ? (ssize_t)(hunk.proposed_start + k) : -1 });
			}
			i = hunk.original_start + hunk.original_count;
			j = hunk.proposed_start + hunk.proposed_count;
			res.lines_removed += hunk.original_count;
			res.lines_added   += hunk.proposed_count;
		}
		emitSame(res.original_lines.size());
		return res;
	}

	std::pair<span_t, span_t> changed_spans (std::string const& lhs, std::string const& rhs)
	{
		auto isContinuation = [](char ch){ return (ch & 0xC0) == 0x80; };

		size_t prefix = 0, limit = std::min(lhs.size(), rhs.size());
		while(prefix < limit && lhs[prefix] == rhs[prefix])
			++prefix;
		// Back off to a character boundary: the byte after the prefix must not
		// continue a sequence on either side.
		auto splitsCharacter = [&](size_t n){ return (n < lhs.size() && isContinuation(lhs[n])) || (n < rhs.size() && isContinuation(rhs[n])); };
		while(prefix > 0 && splitsCharacter(prefix))
			--prefix;

		size_t suffix = 0;
		while(suffix < limit - prefix && lhs[lhs.size()-1-suffix] == rhs[rhs.size()-1-suffix])
			++suffix;
		while(suffix > 0 && isContinuation(lhs[lhs.size()-suffix]))
			--suffix;

		return { { prefix, lhs.size() - suffix }, { prefix, rhs.size() - suffix } };
	}
}
