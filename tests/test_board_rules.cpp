// ======================================================================
// test_board_rules.cpp
//
// Move generation, legality, undo, hashing and SAN for every single-board
// variant:
//   1. perft counts against published values; the variant counts without a
//      published value were computed with python-chess
//   2. seeded random games, checking after every generated move that
//        - the move list has no duplicates and each move is valid
//        - the incremental hash equals the hash of the position set up anew
//        - undoing the move restores FEN and hash
//        - SAN is unambiguous and parses back to the same move
//      and that no other from/to pair is accepted as a legal move
// ======================================================================

#include "db/db_board.h"
#include "db/db_board_base.h"
#include "db/db_common.h"
#include "db/db_home_pawns.h"
#include "db/db_move_list.h"
#include "db/db_signature.h"

#include "mstl/m_string.h"

#include <tcl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

using namespace db;

namespace tcl { namespace bits { Tcl_Interp* interp = nullptr; } }

namespace {

int g_failed = 0;

void fail(char const* what, char const* variant, mstl::string const& fen, char const* move = "")
{
	if (++g_failed <= 20)
		fprintf(stderr, "FAIL: %s [%s] %s %s\n", what, variant, fen.c_str(), move);
}

struct Rules { char const* name; variant::Type variant; };

Rules const AllRules[] =
{
	{ "Normal",     variant::Normal     },
	{ "Crazyhouse", variant::Crazyhouse },
	{ "ThreeCheck", variant::ThreeCheck },
	{ "Giveaway",   variant::Giveaway   },
	{ "Suicide",    variant::Suicide    },
	{ "Losers",     variant::Losers     },
};

void legalMoves(Board const& board, variant::Type variant, MoveList& moves)
{
	board.generateMoves(variant, moves);
	board.filterLegalMoves(moves, variant);
}

uint64_t perft(Board const& board, variant::Type variant, unsigned depth)
{
	MoveList moves;
	legalMoves(board, variant, moves);

	if (depth == 1)
		return moves.size();

	uint64_t n = 0;

	for (unsigned i = 0; i < moves.size(); ++i)
	{
		Board next(board);
		next.doMove(moves[i], variant);
		n += perft(next, variant, depth - 1);
	}

	return n;
}

void testPerft()
{
	struct Case { variant::Type variant; unsigned depth; unsigned long nodes; char const* fen; };

	static Case const Cases[] =
	{
		{ variant::Normal, 4,  197281, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" },
		{ variant::Normal, 4, 4085603, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1" },
		{ variant::Normal, 5,  674624, "8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1" },
		{ variant::Normal, 4,  422333, "r3k2r/Pppp1ppp/1b3nbN/nP6/BBP1P3/q4N2/Pp1P2PP/R2Q1RK1 w kq - 0 1" },
		{ variant::Normal, 4, 2103487, "rnbq1k1r/pp1Pbppp/2p5/8/2B5/8/PPP1NnPP/RNBQK2R w KQ - 1 8" },
		{ variant::Normal, 3,   89890, "r4rk1/1pp1qppp/p1np1n2/2b1p1B1/2B1P1b1/P1NP1N2/1PP1QPPP/R4RK1 w - - 0 10" },
		// Chess 960
		{ variant::Normal, 4,  326672, "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9" },
		{ variant::Normal, 4,  667366, "2nnrbkr/p1qppppp/8/1ppb4/6PP/3PP3/PPP2P2/BQNNRBKR w HEhe - 1 9" },
		{ variant::Crazyhouse, 4, 197281, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1" },
		{ variant::Crazyhouse, 3,  91504, "r2q1b2/p1pkppN1/1p1p3p/3P2p1/PPP3K1/2R1p2P/1BN3P1/Rb1QnBn~R/n b - - 1 18" },
		{ variant::Crazyhouse, 3, 106456, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1" },
		{ variant::ThreeCheck, 4, 4081798, "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1 +2+2" },
		{ variant::Giveaway, 4,  153299, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w - - 0 1" },
		{ variant::Suicide, 5,      778, "8/2p5/8/8/8/8/P7/6K1 w - - 0 1" },
	};

	int const failedBefore = g_failed;

	for (Case const& c : Cases)
	{
		Board board;

		if (!board.setup(c.fen, c.variant))
		{
			fail("perft setup", "", c.fen);
			continue;
		}

		uint64_t nodes = perft(board, c.variant, c.depth);

		if (nodes != c.nodes)
		{
			char buf[80];
			snprintf(buf, sizeof(buf), "depth %u: %llu nodes, expected %lu",
				c.depth, static_cast<unsigned long long>(nodes), c.nodes);
			fail("perft", "", c.fen, buf);
		}
	}

	if (g_failed == failedBefore)
		printf("PASS: testPerft\n");
}

// xorshift: the games must be the same with every C library
struct Random
{
	uint64_t s;
	unsigned below(unsigned n) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return unsigned(s >> 32) % n; }
};

void checkPosition(Board const& board, MoveList const& moves, Rules const& rules)
{
	variant::Type const variant = rules.variant;
	mstl::string const before = board.toFen(variant);

	if (board.hasLegalMove(variant) != !moves.isEmpty())
		fail("hasLegalMove differs from the move list", rules.name, before);

	for (unsigned i = 0; i < moves.size(); ++i)
	{
		Move move = moves[i];
		move.setColor(board.sideToMove());
		mstl::string const name = move.asString();

		for (unsigned k = 0; k < i; ++k)
		{
			if (moves[k].index() == moves[i].index() && moves[k].isPieceDrop() == moves[i].isPieceDrop()
				&& moves[k].promoted() == moves[i].promoted())
			{
				fail("duplicate move", rules.name, before, name.c_str());
			}
		}

		if (!board.isValidMove(move, variant, move::DontAllowIllegalMove))
			fail("legal move rejected by isValidMove", rules.name, before, name.c_str());

		Move printed(move);
		board.prepareForPrint(printed, variant, Board::InternalRepresentation);
		mstl::string san;
		printed.printSAN(san, protocol::Scidb, encoding::Latin1);

		Move parsed;
		if (!board.parseMove(san.c_str(), parsed, variant, move::MustBeUnambiguous, move::DontAllowIllegalMove)
			|| parsed.index() != move.index()
			|| parsed.isPieceDrop() != move.isPieceDrop())
		{
			fail("SAN does not parse back", rules.name, before, san.c_str());
		}

		Board next(board);
		next.prepareUndo(move);
		next.doMove(move, variant);

		mstl::string const after = next.toFen(variant);
		Board fresh;

		if (!fresh.setup(after.c_str(), variant))
			fail("position after the move cannot be set up", rules.name, before, after.c_str());
		else if (fresh.hash() != next.hash())
			fail("incremental hash differs", rules.name, before, after.c_str());
		else if (fresh.pawnHash() != next.pawnHash())
			fail("incremental pawn hash differs", rules.name, before, after.c_str());

		next.undoMove(move, variant);

		if (next.toFen(variant) != before)
			fail("undo does not restore the position", rules.name, before, name.c_str());
		if (next.hash() != board.hash())
			fail("undo does not restore the hash", rules.name, before, name.c_str());
	}
}

// Whatever a user drags or an engine sends: only moves of the move list are legal,
// and with illegal moves allowed the piece must still be able to move this way.
void checkFromTo(Board const& board, MoveList const& moves, Rules const& rules)
{
	mstl::string const fen = board.toFen(rules.variant);

	for (unsigned from = 0; from < 64; ++from)
	{
		for (unsigned to = 0; to < 64; ++to)
		{
			Move move = board.prepareMove(from, to, rules.variant, move::DontAllowIllegalMove);

			if (move)
			{
				bool found = false;
				for (unsigned i = 0; i < moves.size() && !found; ++i)
				{
					found = !moves[i].isPieceDrop()
						&& moves[i].from() == move.from()
						&& moves[i].to() == move.to()
						&& moves[i].isCastling() == move.isCastling();
				}
				if (!found)
					fail("illegal move accepted", rules.name, fen, move.asString().c_str());
			}

			move = board.prepareMove(from, to, rules.variant, move::AllowIllegalMove);

			if (move && move.moved() == piece::King && !move.isCastling())
			{
				int dx = int(move.from() & 7) - int(move.to() & 7);
				int dy = int(move.from() >> 3) - int(move.to() >> 3);
				if (dx*dx > 1 || dy*dy > 1)
					fail("king jumps", rules.name, fen, move.asString().c_str());
			}
		}
	}
}

void testRandomGames()
{
	int const failedBefore = g_failed;
	Random random = { UINT64_C(0x9e3779b97f4a7c15) };
	unsigned positions = 0;

	for (Rules const& rules : AllRules)
	{
		for (unsigned game = 0; game < 60; ++game)
		{
			Board board(Board::standardBoard(rules.variant));

			// every other standard game starts from a Chess 960 position
			if (rules.variant == variant::Normal && (game & 1))
				board.setup(random.below(960) + 1, variant::Normal);

			for (unsigned ply = 0; ply < 160; ++ply)
			{
				// also ends with the third check, or in Losers with a bare king
				if (board.gameIsOver(rules.variant))
					break;

				MoveList moves;
				legalMoves(board, rules.variant, moves);
				checkPosition(board, moves, rules);
				if (positions % 4 == 0)
					checkFromTo(board, moves, rules);
				++positions;

				if (moves.isEmpty())
					break;

				// prefer the moves which change more than one square
				unsigned pick = random.below(moves.size());
				for (unsigned tries = 0; tries < 2; ++tries)
				{
					Move const& m = moves[pick];
					if (m.isCapture() || m.isPromotion() || m.isCastling() || m.isPieceDrop())
						break;
					pick = random.below(moves.size());
				}

				Move move(moves[pick]);
				board.doMove(move, rules.variant);
			}
		}
	}

	if (g_failed == failedBefore)
		printf("PASS: testRandomGames (%u positions)\n", positions);
}

} // namespace

int main()
{
	tag::initialize();
	castling::initialize();
	board::base::initialize();
	Board::initialize();
	HomePawns::initialize();
	Signature::initialize();

	testPerft();
	testRandomGames();

	if (g_failed)
	{
		fprintf(stderr, "FAILED: %d check(s)\n", g_failed);
		return 1;
	}

	printf("ALL BOARD RULES TESTS PASSED\n");
	return 0;
}
