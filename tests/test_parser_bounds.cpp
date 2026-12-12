// ======================================================================
// test_parser_bounds.cpp
//
// Regression tests for binary database parser bounds & DoS hardening:
//   1. 2CBH parseCbgTree recursion depth limit (> 256 levels rejected)
//   2. CBV LZ77 decompression bomb rejected at block size limit
//   3. CBH GameDecoder annotation rawLen < 6 underflow & decodeTraining
//      record-boundary isolation (malformed 0x09 cannot desync next 0x02)
//   4. SCI Decoder::stripTags / skipString bounds check on unterminated tags
//   5. SCI Codec namebase entry-0 out-of-bounds index & prefix > prevLen
// ======================================================================

#include "db/db_annotation.h"
#include "db/db_board.h"
#include "db/db_board_base.h"
#include "db/db_comment.h"
#include "db/db_consumer.h"
#include "db/db_database.h"
#include "db/db_exception.h"
#include "db/db_game_data.h"
#include "db/db_home_pawns.h"
#include "db/db_mark_set.h"
#include "db/db_move_info_set.h"
#include "db/db_move_node.h"
#include "db/db_pgn_reader.h"
#include "db/db_signature.h"
#include "db/2cbh/2cbh_annotations.h"
#include "db/2cbh/2cbh_move16.h"
#include "db/2cbh/cb2_eco.h"
#include "db/2cbh/cb2_writer.h"
#include "db/cbh/cbh_game_decoder.h"
#include "db/cbv/cbv_codec.h"
#include "db/cql/cql_game_matcher.h"
#include "db/cql/cql_match.h"
#include "db/sci/sci_common.h"
#include "db/sci/sci_decoder.h"
#include "db/sci/sci_encoder.h"
#include "db/si3/si3_encoder.h"
#include "sys/sys_utf8_codec.h"
#include "util/u_byte_stream.h"
#include "util/u_progress.h"
#include "mstl/m_ifstream.h"
#include "mstl/m_sstream.h"
#include "mstl/m_string.h"
#include "mstl/m_vector.h"

#include <tcl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

using namespace db;

namespace tcl { namespace bits { Tcl_Interp* interp = nullptr; } }

namespace {

int g_failed = 0;

#define EXPECT_TRUE(cond, msg) do { \
	if (!(cond)) { \
		fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, msg); \
		++g_failed; \
	} \
} while (0)

struct TclInterpreter
{
	TclInterpreter()  { tcl::bits::interp = Tcl_CreateInterp(); Tcl_Init(tcl::bits::interp); }
	~TclInterpreter() { Tcl_DeleteInterp(tcl::bits::interp); tcl::bits::interp = nullptr; }
};

class QuietPgnReader : public PgnReader
{
public:
	QuietPgnReader(mstl::istream& stream, variant::Type v, mstl::string const& encoding)
		:PgnReader(stream, v, encoding, PgnReader::File, PgnReader::Normalize, PgnReader::UseResultTag) {}
	void warning(Warning, unsigned, unsigned, unsigned, variant::Type, mstl::string const&, mstl::string const&) override {}
	void error(Error, unsigned, unsigned, unsigned, variant::Type, mstl::string const&, mstl::string const&, mstl::string const&) override {}
	void error(save::State, unsigned, unsigned, variant::Type) override {}
};

void initializeStatics()
{
	db::tag::initialize();
	db::castling::initialize();
	db::board::base::initialize();
	db::Board::initialize();
	db::HomePawns::initialize();
	db::Signature::initialize();
	db::sci::Encoder::initialize();
	db::si3::Encoder::initialize();
}

void writeLE16(std::vector<unsigned char>& out, uint16_t v)
{
	out.push_back(v & 0xff);
	out.push_back((v >> 8) & 0xff);
}

void writeLE32(std::vector<unsigned char>& out, uint32_t v)
{
	out.push_back(v & 0xff);
	out.push_back((v >> 8) & 0xff);
	out.push_back((v >> 16) & 0xff);
	out.push_back((v >> 24) & 0xff);
}

void writeBE16(std::vector<unsigned char>& out, uint16_t v)
{
	out.push_back((v >> 8) & 0xff);
	out.push_back(v & 0xff);
}

void writeBE24(std::vector<unsigned char>& out, uint32_t v)
{
	out.push_back((v >> 16) & 0xff);
	out.push_back((v >> 8) & 0xff);
	out.push_back(v & 0xff);
}

void test2cbhTreeDepthLimit()
{
	// 1. Shallow valid tree (depth 3): each node has 1 move + 1 marker + 0xffff,
	//    final leaf has 1 move + 0xffff.
	{
		std::vector<uint16_t> region;
		for (int i = 0; i < 3; ++i)
		{
			region.push_back(0x0001);
			region.push_back(0xfffd);
			region.push_back(0xffff);
		}
		region.push_back(0x0001);
		region.push_back(0xffff);

		mstl::vector<uint32_t> rootMarkers;
		rootMarkers.push_back(1);
		mstl::vector<cb2::CbgNode> pool;
		mstl::vector<uint32_t> rootsDoc;
		mstl::vector<uint32_t> rootInsert;

		bool ok = cb2::parseCbgTree(region.data(), uint32_t(region.size()),
		                            rootMarkers, pool, rootsDoc, rootInsert);
		EXPECT_TRUE(ok, "shallow valid 2CBH variation tree should parse");
		EXPECT_TRUE(pool.size() == 4, "shallow 2CBH tree should have 4 nodes");
	}

	// 2. Excessively deep tree (depth 300 > 256): must fail cleanly without stack overflow.
	{
		std::vector<uint16_t> region;
		for (int i = 0; i < 300; ++i)
		{
			region.push_back(0x0001);
			region.push_back(0xfffd);
			region.push_back(0xffff);
		}
		region.push_back(0x0001);
		region.push_back(0xffff);

		mstl::vector<uint32_t> rootMarkers;
		rootMarkers.push_back(1);
		mstl::vector<cb2::CbgNode> pool;
		mstl::vector<uint32_t> rootsDoc;
		mstl::vector<uint32_t> rootInsert;

		bool ok = cb2::parseCbgTree(region.data(), uint32_t(region.size()),
		                            rootMarkers, pool, rootsDoc, rootInsert);
		EXPECT_TRUE(!ok, "300-level deep 2CBH variation tree must be rejected");
	}

	printf("PASS: test2cbhTreeDepthLimit\n");
}

void testCbvDecompressionBomb(mstl::string const& tmpDir)
{
	// Craft a minimal valid CBV with 1 member ("bomb.cbh") and 1 LZ77 block
	// that expands ~16 KB of Long-RLE opcodes past the 16 MiB block cap.
	std::vector<unsigned char> blockPayload;
	blockPayload.push_back(0x01); // compFlag: LZ77 compressed, not Huffman

	// Each group of 16 Long-RLE opcodes:
	//   mask = 0xffff (2 bytes) + 16 * (0x1f, 0xff, 'A') (48 bytes)
	//   expands 50 bytes -> 16 * 4114 = 65,824 bytes.
	// 300 groups = 15,000 bytes -> ~19.7 MiB (> 16 MiB block cap).
	for (int g = 0; g < 300; ++g)
	{
		writeLE16(blockPayload, 0xffff);
		for (int k = 0; k < 16; ++k)
		{
			blockPayload.push_back(0x1f);
			blockPayload.push_back(0xff);
			blockPayload.push_back('A');
		}
	}

	std::vector<unsigned char> memberData;
	writeLE16(memberData, uint16_t(blockPayload.size()));
	writeLE16(memberData, 0);
	memberData.insert(memberData.end(), blockPayload.begin(), blockPayload.end());

	std::vector<unsigned char> cbv;
	writeLE16(cbv, 8);   // headerSize
	writeLE16(cbv, 1);   // numEntries
	writeLE16(cbv, 140); // entryRecordSize
	writeLE16(cbv, 1);   // version

	// 140-byte entry record: 132-byte name + u32 storedSize + u32 decompressedSize
	std::vector<unsigned char> rec(140, 0);
	memcpy(rec.data(), "bomb.cbh", 8);
	uint32_t sz = uint32_t(memberData.size());
	rec[132] = sz & 0xff;
	rec[133] = (sz >> 8) & 0xff;
	rec[134] = (sz >> 16) & 0xff;
	rec[135] = (sz >> 24) & 0xff;
	cbv.insert(cbv.end(), rec.begin(), rec.end());
	cbv.insert(cbv.end(), memberData.begin(), memberData.end());

	mstl::string cbvPath(tmpDir + "/bomb.cbv");
	FILE* f = fopen(cbvPath.c_str(), "wb");
	EXPECT_TRUE(f != nullptr, "open bomb.cbv for write");
	if (f) { fwrite(cbv.data(), 1, cbv.size(), f); fclose(f); }

	bool caught = false;
	try
	{
		cbv::Codec codec;
		util::Progress& progress = util::Progress::null();
		codec.doOpen(tmpDir + "/bomb", "cbv", sys::utf8::Codec::utf8(), progress);
	}
	catch (IOException const& e)
	{
		caught = (e.errorType() == IOException::Corrupted);
	}
	EXPECT_TRUE(caught, "CBV LZ77 bomb must raise IOException::Corrupted");
	printf("PASS: testCbvDecompressionBomb\n");
}

void testCbhAnnotationBounds()
{
	sys::utf8::Codec codec(sys::utf8::Codec::latin1());

	// 0-move CBH game stream: 4-byte header (bit 30 clear = standard board,
	// bit 31 clear = no Chess960) + single end-of-game token.
	// In CBH cipher, byte 0 is XORed with cipher byte at move count 0 (0xa2);
	// Token_Pop in cbh_decoder is 0x0c -> encoded byte = 0x0c ^ 0xa2 = 0xae?
	// Even simpler: empty move stream after 4-byte header stops via getAnnotation
	// in GameDecoder::doDecoding(GameData&) at root (moveNo = -1) before decodeMoves.
	// Wait: let's verify decodeMoves stops cleanly on an encoded Token_Pop.
	// Better yet, let's test both rawLen < 6 and training record isolation!

	// Case A: annotation record with rawLen = 4 (< 6) must not underflow.
	{
		unsigned char gbuf[4] = { 0x00, 0x00, 0x00, 0x04 };
		std::vector<unsigned char> abuf;
		writeBE24(abuf, 0xffffff); // moveNo = -1 (game-level)
		abuf.push_back(0x02);      // comment
		writeBE16(abuf, 4);        // rawLen < 6 (previously underflowed to ~0u - 1)
		abuf.push_back('X');
		abuf.push_back('Y');

		util::ByteStream gStrm(gbuf, sizeof(gbuf));
		util::ByteStream aStrm(abuf.data(), abuf.size());
		cbh::GameDecoder dec(gStrm, aStrm, codec, false);
		GameData data;
		try { dec.doDecoding(data); } catch (...) {}
		EXPECT_TRUE(aStrm.remaining() == 0, "CBH annotation rawLen < 6 should safely drain stream without underflow");
	}

	// Case B: malformed 0x09 training record claiming 50 string-set entries
	// inside a 13-byte payload, followed immediately by a valid 0x02 comment.
	// Record-bounded parsing must skip the bad 0x09 cleanly and still decode 0x02.
	{
		unsigned char gbuf[4] = { 0x00, 0x00, 0x00, 0x04 };
		std::vector<unsigned char> abuf;

		// Record 1: type 0x09 (training), payload length = 13 -> rawLen = 19
		writeBE24(abuf, 0xffffff);
		abuf.push_back(0x09);
		writeBE16(abuf, 6 + 13);
		writeLE16(abuf, 1);  // version
		abuf.push_back(1);   // qtype = 1
		writeLE16(abuf, 13); // data length
		writeLE32(abuf, 60); // allotted time
		writeLE16(abuf, 10); // max points
		writeLE16(abuf, 50); // string-set count = 50 (far more than 0 remaining bytes in this record!)

		// Record 2: type 0x02 (post comment), payload = u16 country(0) + "HELLO" (7 bytes) -> rawLen = 13
		writeBE24(abuf, 0xffffff);
		abuf.push_back(0x02);
		writeBE16(abuf, 6 + 7);
		writeBE16(abuf, 0); // country = ALL
		abuf.push_back('H');
		abuf.push_back('E');
		abuf.push_back('L');
		abuf.push_back('L');
		abuf.push_back('O');

		util::ByteStream gStrm(gbuf, sizeof(gbuf));
		util::ByteStream aStrm(abuf.data(), abuf.size());
		cbh::GameDecoder dec(gStrm, aStrm, codec, false);
		GameData data;
		try { dec.doDecoding(data); } catch (...) {}
		Comment const& c = data.m_startNode->comment(move::Post);
		mstl::string const& txt = c.content();
		EXPECT_TRUE(txt.find("HELLO") != mstl::string::npos,
		            "following 0x02 comment must still decode after malformed 0x09 training record");
	}

	printf("PASS: testCbhAnnotationBounds\n");
}

void testSciDecoderUnterminatedTag()
{
	// Craft a minimal SCI game stream with TagSection set, pointing to an
	// ExtraTag whose name is NOT NUL-terminated before end of stream.
	std::vector<unsigned char> buf;
	// 2-byte flags: TagSection (0x2000) | standard start position (idn = 518 = 0x0206)
	uint16_t flags = db::sci::flags::TagSection | 518;
	writeBE16(buf, flags);
	// 3-byte offset to sections = 5 (right after header)
	writeBE24(buf, 5);
	// Tag section: tag::ExtraTag followed by unterminated bytes (no 0x00!)
	buf.push_back(static_cast<unsigned char>(tag::ExtraTag));
	buf.push_back('F');
	buf.push_back('O');
	buf.push_back('O');

	util::ByteStream strm(buf.data(), buf.size());
	db::sci::Decoder dec(strm, variant::Normal, 96);
	db::sci::Decoder::TagMap tags;

	bool caught = false;
	try
	{
		dec.stripTags(tags);
	}
	catch (IOException const& e)
	{
		caught = (e.errorType() == IOException::Corrupted);
	}
	EXPECT_TRUE(caught, "SCI stripTags must reject unterminated tag string with IOException::Corrupted");
	printf("PASS: testSciDecoderUnterminatedTag\n");
}

void copyFile(mstl::string const& src, mstl::string const& dst)
{
	FILE* in = fopen(src.c_str(), "rb");
	FILE* out = fopen(dst.c_str(), "wb");
	EXPECT_TRUE(in && out, "copyFile open");
	if (in && out)
	{
		char buf[4096];
		size_t n;
		while ((n = fread(buf, 1, sizeof(buf), in)) > 0)
			fwrite(buf, 1, n, out);
	}
	if (in) fclose(in);
	if (out) fclose(out);
}

void testSciNamebaseBounds(mstl::string const& tmpDir)
{
	char const* pgnText =
		"[Event \"AlphaEvent\"]\n[Site \"AlphaSite\"]\n[Date \"2024.01.01\"]\n"
		"[White \"Al\"]\n[Black \"AlphaLongPlayerName\"]\n[Result \"1-0\"]\n\n1.e4 e5 1-0\n\n";

	mstl::string pgnPath(tmpDir + "/nb.pgn");
	mstl::string sciPath(tmpDir + "/nb.sci");
	{
		FILE* f = fopen(pgnPath.c_str(), "wb");
		EXPECT_TRUE(f != nullptr, "write nb.pgn");
		if (f) { fwrite(pgnText, 1, strlen(pgnText), f); fclose(f); }
	}

	util::Progress& progress = util::Progress::null();
	{
		Database db(sciPath, sys::utf8::Codec::utf8(), storage::OnDisk, variant::Normal);
		mstl::ifstream pgn(pgnPath, mstl::ios_base::in | mstl::ios_base::binary);
		QuietPgnReader reader(pgn, variant::Normal, sys::utf8::Codec::automatic());
		db.importGames(reader, progress);
		db.save(progress);
		db.close();
	}

	// Read .scn bytes and locate the "players\0" tag section.
	mstl::string scnPath(tmpDir + "/nb.scn");
	std::vector<unsigned char> scn;
	{
		FILE* f = fopen(scnPath.c_str(), "rb");
		EXPECT_TRUE(f != nullptr, "read nb.scn");
		if (f)
		{
			fseek(f, 0, SEEK_END);
			long sz = ftell(f);
			fseek(f, 0, SEEK_SET);
			scn.resize(size_t(sz));
			size_t got = fread(scn.data(), 1, scn.size(), f);
			(void)got;
			fclose(f);
		}
	}

	// Find 8-byte "player\0\0" tag in .scn.
	size_t playerTagPos = scn.size();
	for (size_t i = 0; i + 24 < scn.size(); ++i)
	{
		if (memcmp(scn.data() + i, "player\0\0", 8) == 0)
		{
			playerTagPos = i;
			break;
		}
	}
	EXPECT_TRUE(playerTagPos < scn.size(), "locate players tag in .scn");
	if (playerTagPos >= scn.size())
		return;

	// Layout after 8-byte "players\0":
	//   u24 size, u24 maxFreq, u24 maxUsage, u24 nextId (12 bytes total)
	//   Entry 0: u24 index, u8 length, char[length], u8 flags (+ optional extras)
	//   Entry 1: u24 index, u8 prefix, u8 length, char[length - prefix], ...
	size_t entry0Off = playerTagPos + 8 + 12;

	// Test 5A: Corrupt entry 0's 24-bit index to 0x00ffff (>= nextId).
	{
		mstl::string badBase(tmpDir + "/nb_bad_idx");
		copyFile(tmpDir + "/nb.sci", badBase + ".sci");
		copyFile(tmpDir + "/nb.scg", badBase + ".scg");

		std::vector<unsigned char> patched = scn;
		patched[entry0Off + 0] = 0x00;
		patched[entry0Off + 1] = 0xff;
		patched[entry0Off + 2] = 0xff;

		FILE* f = fopen((badBase + ".scn").c_str(), "wb");
		fwrite(patched.data(), 1, patched.size(), f);
		fclose(f);

		bool caught = false;
		try
		{
			Database db(badBase + ".sci", sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
			db.close();
		}
		catch (IOException const& e)
		{
			caught = (e.errorType() == IOException::Corrupted);
		}
		EXPECT_TRUE(caught, "SCI namebase entry-0 index >= nextId must raise IOException::Corrupted");
	}

	// Test 5B: Corrupt entry 1's prefix to exceed entry 0's prevLen (2 for "Al")
	// while staying <= entry 1's length (19 for "AlphaLongPlayerName").
	{
		unsigned len0 = scn[entry0Off + 3];
		size_t flags0Off = entry0Off + 4 + len0;
		unsigned flags0 = scn[flags0Off];
		size_t entry1Off = flags0Off + 1;
		if (flags0 & 0x40) entry1Off += 2;
		if (flags0 & 0x80) entry1Off += 4;

		unsigned len1 = scn[entry1Off + 4];
		EXPECT_TRUE(len0 < len1 && len1 >= 10, "expected entry0 ('Al') shorter than entry1 ('AlphaLongPlayerName')");

		mstl::string badBase(tmpDir + "/nb_bad_pfx");
		copyFile(tmpDir + "/nb.sci", badBase + ".sci");
		copyFile(tmpDir + "/nb.scg", badBase + ".scg");

		std::vector<unsigned char> patched = scn;
		// Set prefix = len0 + 5 (<= len1, but > prevLen!)
		patched[entry1Off + 3] = static_cast<unsigned char>(len0 + 5);

		FILE* f = fopen((badBase + ".scn").c_str(), "wb");
		fwrite(patched.data(), 1, patched.size(), f);
		fclose(f);

		bool caught = false;
		try
		{
			Database db(badBase + ".sci", sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
			db.close();
		}
		catch (IOException const& e)
		{
			caught = (e.errorType() == IOException::Corrupted);
		}
		EXPECT_TRUE(caught, "SCI namebase prefix > prevLen must raise IOException::Corrupted");
	}

	printf("PASS: testSciNamebaseBounds\n");
}

void testNamebaseBulkRoundTrip(mstl::string const& tmpDir)
{
	// Exercise the deferred-sort + hash fast path (> HashThreshold = 64) across
	// players, events, sites, and annotators with duplicates and out-of-order names,
	// then save to .sci/.scn/.scg, reload, and verify every game & sorted lookup.
	mstl::string pgnPath(tmpDir + "/nb_bulk.pgn");
	mstl::string sciPath(tmpDir + "/nb_bulk.sci");

	unsigned const N = 220;
	{
		FILE* f = fopen(pgnPath.c_str(), "wb");
		EXPECT_TRUE(f != nullptr, "open nb_bulk.pgn for write");
		if (f)
		{
			for (unsigned i = 0; i < N; ++i)
			{
				// Reverse-ordered + interleaved duplicates to stress hashing & sorting
				unsigned wIdx = (N - 1 - i);
				unsigned bIdx = (i * 37) % N;
				unsigned evIdx = (149 - (i % 150));
				unsigned stIdx = (evIdx * 13) % 120;
				unsigned anIdx = (89 - (i % 90));
				fprintf(f,
					"[Event \"Evt_%04u\"]\n"
					"[Site \"Site_%04u\"]\n"
					"[Date \"2024.01.01\"]\n"
					"[Round \"%u\"]\n"
					"[White \"Player_%04u\"]\n"
					"[Black \"Player_%04u\"]\n"
					"[Annotator \"Anno_%04u\"]\n"
					"[Result \"1-0\"]\n\n"
					"1.e4 e5 1-0\n\n",
					evIdx, stIdx, i + 1, wIdx, bIdx, anIdx);
			}
			fclose(f);
		}
	}

	util::Progress& progress = util::Progress::null();
	{
		Database db(sciPath, sys::utf8::Codec::utf8(), storage::OnDisk, variant::Normal);
		mstl::ifstream pgn(pgnPath, mstl::ios_base::in | mstl::ios_base::binary);
		QuietPgnReader reader(pgn, variant::Normal, sys::utf8::Codec::automatic());
		db.importGames(reader, progress);
		db.save(progress);
		db.close();
	}

	{
		Database db(sciPath, sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
		EXPECT_TRUE(db.countGames() == N, "nb_bulk should reload all N games");

		Namebase const& players = db.namebase(Namebase::Player);
		Namebase const& events  = db.namebase(Namebase::Event);
		Namebase const& sites   = db.namebase(Namebase::Site);
		Namebase const& annos   = db.namebase(Namebase::Annotator);

		EXPECT_TRUE(players.size() == N, "expected exact deduplicated player count");
		EXPECT_TRUE(events.size() == 150, "expected exact deduplicated event count");
		EXPECT_TRUE(sites.size() == 120, "expected exact deduplicated site count");
		EXPECT_TRUE(annos.size() == 90, "expected exact deduplicated annotator count");

		// Verify strict sorted order across all four namebases
		for (unsigned i = 1; i < players.size(); ++i)
			EXPECT_TRUE(*players.playerAt(i - 1) < *players.playerAt(i), "players must stay strictly sorted");
		for (unsigned i = 1; i < events.size(); ++i)
			EXPECT_TRUE(*events.eventAt(i - 1) < *events.eventAt(i), "events must stay strictly sorted");
		for (unsigned i = 1; i < sites.size(); ++i)
			EXPECT_TRUE(*sites.siteAt(i - 1) < *sites.siteAt(i), "sites must stay strictly sorted");
		for (unsigned i = 1; i < annos.size(); ++i)
			EXPECT_TRUE(*annos.entryAt(i - 1) < *annos.entryAt(i), "annotators must stay strictly sorted");

		// Verify every reloaded game maps back to the exact original names
		for (unsigned i = 0; i < N; ++i)
		{
			unsigned wIdx = (N - 1 - i);
			unsigned bIdx = (i * 37) % N;
			unsigned evIdx = (149 - (i % 150));
			unsigned stIdx = (evIdx * 13) % 120;
			unsigned anIdx = (89 - (i % 90));
			char expW[32], expB[32], expE[32], expS[32], expA[32];
			snprintf(expW, sizeof(expW), "Player_%04u", wIdx);
			snprintf(expB, sizeof(expB), "Player_%04u", bIdx);
			snprintf(expE, sizeof(expE), "Evt_%04u", evIdx);
			snprintf(expS, sizeof(expS), "Site_%04u", stIdx);
			snprintf(expA, sizeof(expA), "Anno_%04u", anIdx);

			GameInfo const& info = db.gameInfo(i);
			EXPECT_TRUE(info.playerName(color::White) == expW, "reloaded White player mismatch");
			EXPECT_TRUE(info.playerName(color::Black) == expB, "reloaded Black player mismatch");
			EXPECT_TRUE(info.event() == expE, "reloaded Event mismatch");
			EXPECT_TRUE(info.site() == expS, "reloaded Site mismatch");
			EXPECT_TRUE(info.annotator() == expA, "reloaded Annotator mismatch");
		}

		// Verify binary search / lookupPosition work after reload
		EXPECT_TRUE(players.search(mstl::string("Player_0123")) >= 0, "players.search must find Player_0123");
		EXPECT_TRUE(annos.findAnnotatorIndex(mstl::string("Anno_0042")) >= 0, "findAnnotatorIndex must find Anno_0042");
		db.close();
	}

	printf("PASS: testNamebaseBulkRoundTrip\n");
}

void testCqlRayAndForAnyVariations(mstl::string const& tmpDir)
{
	// 1. CQL :ray with < 2 designators must fail cleanly at parse time.
	{
		cql::Match m;
		cql::Match::Error err = cql::error::No_Error;
		m.parse("(match (position :ray ()))", err);
		EXPECT_TRUE(err == cql::error::Missing_Parameter, "CQL :ray () must fail with Missing_Parameter");

		cql::Match m2;
		err = cql::error::No_Error;
		m2.parse("(match (position :ray (Q)))", err);
		EXPECT_TRUE(err == cql::error::Missing_Parameter, "CQL :ray (Q) must fail with Missing_Parameter");
	}

	// Build a small SCI DB with positions for multi-ray counts and :forany variations.
	mstl::string pgnPath(tmpDir + "/cql_reg.pgn");
	mstl::string sciPath(tmpDir + "/cql_reg.sci");
	char const* pgnText =
		// Game 0: 2 horizontal R->p rays (a5<-d5->h5)
		"[Event \"RayH\"]\n[Site \"?\"]\n[Date \"2024.01.01\"]\n[Round \"1\"]\n"
		"[White \"W\"]\n[Black \"B\"]\n[Result \"*\"]\n"
		"[SetUp \"1\"]\n[FEN \"4k3/8/8/p2R3p/8/8/8/4K3 w - - 0 1\"]\n\n1. Ke2 *\n\n"
		// Game 1: 2 vertical R->p rays (d7<-d5->d3)
		"[Event \"RayV\"]\n[Site \"?\"]\n[Date \"2024.01.01\"]\n[Round \"2\"]\n"
		"[White \"W\"]\n[Black \"B\"]\n[Result \"*\"]\n"
		"[SetUp \"1\"]\n[FEN \"4k3/3p4/8/3R4/8/3p4/8/4K3 w - - 0 1\"]\n\n1. Ke2 *\n\n"
		// Game 2: 2 diagonal B->p rays (b7<-d5->f7)
		"[Event \"RayD\"]\n[Site \"?\"]\n[Date \"2024.01.01\"]\n[Round \"3\"]\n"
		"[White \"W\"]\n[Black \"B\"]\n[Result \"*\"]\n"
		"[SetUp \"1\"]\n[FEN \"4k3/1p3p2/8/3B4/8/8/8/4K3 w - - 0 1\"]\n\n1. Ke2 *\n\n"
		// Game 3: mainline 1.e4 with two sibling variations (1.d4 d5) and (1.e3 c5)
		"[Event \"ForAnyVar\"]\n[Site \"?\"]\n[Date \"2024.01.01\"]\n[Round \"4\"]\n"
		"[White \"W\"]\n[Black \"B\"]\n[Result \"*\"]\n\n"
		"1. e4 (1. d4 d5) (1. e3 c5) 1... d5 2. exd5 *\n\n";
	{
		FILE* f = fopen(pgnPath.c_str(), "wb");
		EXPECT_TRUE(f != nullptr, "open cql_reg.pgn");
		if (f) { fwrite(pgnText, 1, strlen(pgnText), f); fclose(f); }
	}

	util::Progress& progress = util::Progress::null();
	{
		Database db(sciPath, sys::utf8::Codec::utf8(), storage::OnDisk, variant::Normal);
		mstl::ifstream pgn(pgnPath, mstl::ios_base::in | mstl::ios_base::binary);
		QuietPgnReader reader(pgn, variant::Normal, sys::utf8::Codec::automatic());
		db.importGames(reader, progress);
		db.save(progress);
		db.close();
	}

	{
		Database db(sciPath, sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
		EXPECT_TRUE(db.countGames() == 4, "cql_reg DB should have 4 games");

		auto runQuery = [&](unsigned gameIdx, char const* q) -> int {
			cql::Match match;
			cql::Match::Error err = cql::error::No_Error;
			match.parse(q, err);
			EXPECT_TRUE(err == cql::error::No_Error, q);
			return cql::matchGame(db, variant::Normal, gameIdx, match);
		};

		// 2. Multi-ray counts must not be clamped to 1 (bool -> unsigned).
		EXPECT_TRUE(runQuery(0, "(match (position :rayhorizontal (R p) 2))") >= 0,
		            ":rayhorizontal count 2 must match");
		EXPECT_TRUE(runQuery(0, "(match (position :rayhorizontal (R p) 3))") < 0,
		            ":rayhorizontal count 3 must not match");
		EXPECT_TRUE(runQuery(1, "(match (position :rayvertical (R p) 2))") >= 0,
		            ":rayvertical count 2 must match");
		EXPECT_TRUE(runQuery(1, "(match (position :rayvertical (R p) 3))") < 0,
		            ":rayvertical count 3 must not match");
		EXPECT_TRUE(runQuery(2, "(match (position :raydiagonal (B p) 2))") >= 0,
		            ":raydiagonal count 2 must match");
		EXPECT_TRUE(runQuery(2, "(match (position :raydiagonal (B p) 3))") < 0,
		            ":raydiagonal count 3 must not match");

		// 3. :forany + :variations piece-tag synchronization across sibling variations:
		//    Mainline plays 1.e4; sibling var 1 plays 1.d4 d5; sibling var 2 plays 1.e3 c5
		//    (moving the SAME e2 pawn that mainline already moved to e4).
		EXPECT_TRUE(runQuery(3, "(match :forany ep [P] (position :variations $ep[e2]) (position :variations $ep[e3]))") >= 0,
		            ":forany must restore pre-move mark into second sibling variation (1.e3)");
		//    Negative control: d4 in var 1 is the d2-pawn, not the e2-pawn.
		EXPECT_TRUE(runQuery(3, "(match :forany ep [P] (position :variations $ep[e2]) (position :variations $ep[d4]))") < 0,
		            ":forany must not confuse d2-pawn with e2-pawn inside variations");
		//    And after both variations end, mainline restores post-1.e4 marks so 2.exd5 tracks e2->d5.
		EXPECT_TRUE(runQuery(3, "(match :forany ep [P] (position :variations $ep[e2]) (position :variations $ep[d5]))") >= 0,
		            ":forany must restore post-move mainline marks after variations end");

		db.close();
	}

	printf("PASS: testCqlRayAndForAnyVariations\n");
}

struct RecordingConsumer : public db::Consumer
{
	RecordingConsumer() : db::Consumer(format::Pgn, "utf-8", TagBits(), false) {}
	format::Type format() const override { return format::Pgn; }
	void start() override {}
	void finish() override {}
	bool beginGame(TagSet const&) override { return true; }
	save::State endGame(TagSet const&) override { return save::Ok; }
	void beginMoveSection() override {}
	void endMoveSection(result::ID) override {}
	void beginVariation() override {}
	void endVariation(bool) override {}
	void sendPrecedingComment(Comment const&, Annotation const&, MarkSet const&) override {}
	void sendTrailingComment(Comment const&, bool) override {}
	void sendComment(Comment const&) override {}
	void sendMoveInfo(MoveInfoSet const&) override {}
	bool sendMove(Move const&) override
	{
		preComments.push_back(mstl::string());
		postComments.push_back(mstl::string());
		nags.push_back(Annotation());
		return true;
	}
	bool sendMove(Move const&, Annotation const& a, MarkSet const&,
	              Comment const& pre, Comment const& post) override
	{
		preComments.push_back(pre.content());
		postComments.push_back(post.content());
		nags.push_back(a);
		return true;
	}

	mstl::vector<mstl::string> preComments;
	mstl::vector<mstl::string> postComments;
	mstl::vector<Annotation> nags;
};

void testPgnFinalCommentNoDuplicate()
{
	// Move 1...e5 has pre-comment "{Draw agreed}" (stripped by filterFinalComments
	// in Normalize mode, dropping m_postIndex from 1 to 0) and post-comment "{Keep me}".
	// Pre-comment must be empty, not a duplicate of "Keep me".
	mstl::string pgn =
		"[Event \"T\"]\n[Site \"?\"]\n[Date \"2024.01.01\"]\n[Round \"1\"]\n"
		"[White \"W\"]\n[Black \"B\"]\n[Result \"1/2-1/2\"]\n\n"
		"1. e4 {first} {Draw agreed} e5 {Keep me} 1/2-1/2\n";

	mstl::istringstream strm(pgn);
	QuietPgnReader reader(strm, variant::Normal, sys::utf8::Codec::utf8());
	RecordingConsumer cons;
	reader.setConsumer(&cons);
	reader.process(util::Progress::null());

	EXPECT_TRUE(cons.preComments.size() == 2, "expected 2 moves decoded from PGN");
	if (cons.preComments.size() == 2)
	{
		EXPECT_TRUE(cons.preComments[1].empty(),
		            "stripped pre-comment on final move must not duplicate post-comment");
		EXPECT_TRUE(cons.postComments[1] == "Keep me",
		            "surviving post-comment on final move must remain 'Keep me'");
	}

	printf("PASS: testPgnFinalCommentNoDuplicate\n");
}

void test2cbhDuplicateNagsAndEco(mstl::string const& tmpDir)
{
	mstl::string root(tmpDir + "/cb2_dup");

	cb2::WriteGame wg;
	wg.white = "White";
	wg.black = "Black";
	wg.event = "Event";
	wg.site = "Site";
	wg.round = "1";
	wg.result = "*";
	wg.eco = "C20";
	wg.setup = -1;
	wg.moves.push_back(cb2::Move16_GameStart);
	{
		Board b(Board::standardBoard(variant::Normal));
		Move m = b.parseMove("e4", variant::Normal);
		b.prepareUndo(m);
		uint16_t tok = 0;
		EXPECT_TRUE(cb2::encodeMove16(b, m, tok), "encode e4");
		wg.moves.push_back(tok);
		b.doMove(m, variant::Normal);
		m = b.parseMove("e5", variant::Normal);
		b.prepareUndo(m);
		EXPECT_TRUE(cb2::encodeMove16(b, m, tok), "encode e5");
		wg.moves.push_back(tok);
	}
	wg.moves.push_back(cb2::Move16_Terminator);

	mstl::vector<cb2::WriteGame> games;
	games.push_back(wg);
	mstl::string err;
	EXPECT_TRUE(cb2::writeDatabase(root, games, &err), "write minimal 2CBH database");

	// Patch .2cba to contain duplicate NAGs on move 0 (e4): primary NAG=1, extra NAGs=[1, 3].
	// Record layout: 12-byte file header + 26-byte record header + payload + 8-byte trailer.
	{
		std::vector<unsigned char> payload;
		writeLE32(payload, 0); // position = 0 (first move, e4)
		writeLE32(payload, 3); // 3 sub-items
		// NAG 1
		writeLE16(payload, 3); writeLE16(payload, 1); payload.push_back(0);
		// Duplicate NAG 1
		writeLE16(payload, 3); writeLE16(payload, 1); payload.push_back(0);
		// Distinct NAG 3
		writeLE16(payload, 3); writeLE16(payload, 3); payload.push_back(0);
		// End marker
		writeLE32(payload, 0x7fffffffu);

		uint64_t const recSize = 26 + payload.size() + 8;
		uint64_t const totalSize = 12 + recSize;

		std::vector<unsigned char> cba;
		// 12-byte file header: u64 totalSize + u16 12 + u16 0
		writeLE32(cba, uint32_t(totalSize & 0xffffffffu));
		writeLE32(cba, uint32_t(totalSize >> 32));
		writeLE16(cba, 12);
		writeLE16(cba, 0);
		// 26-byte record header: magic(8) + dataSize(4) + extraSize(4) + reserved(8) + flags(2)
		writeLE32(cba, 0x55667788u); writeLE32(cba, 0x11223344u);
		writeLE32(cba, uint32_t(payload.size()));
		writeLE32(cba, 0);
		writeLE32(cba, 0); writeLE32(cba, 0);
		writeLE16(cba, 0x2000);
		cba.insert(cba.end(), payload.begin(), payload.end());
		// 8-byte trailer
		writeLE32(cba, uint32_t(recSize & 0xffffffffu));
		writeLE32(cba, uint32_t(recSize >> 32));

		FILE* f = fopen((root + ".2cba").c_str(), "wb");
		EXPECT_TRUE(f != nullptr, "rewrite .2cba with duplicate NAGs");
		if (f) { fwrite(cba.data(), 1, cba.size(), f); fclose(f); }
	}

	// Open and decode game 0 through cb2::Codec -> must not assert on duplicate NAG
	// and must preserve order [1, 3].
	{
		util::Progress& progress = util::Progress::null();
		Database db(root + ".2cbh", sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
		RecordingConsumer cons;
		db.exportGame(0, cons);
		EXPECT_TRUE(cons.nags.size() == 2, "2CBH game should decode 2 moves");
		if (cons.nags.size() >= 1)
		{
			EXPECT_TRUE(cons.nags[0].count() == 2, "duplicate NAG must be deduplicated to 2 NAGs");
			EXPECT_TRUE(cons.nags[0].count() == 2 && cons.nags[0][0] == nag::ID(1) && cons.nags[0][1] == nag::ID(3),
			            "primary NAG must come before extra NAGs");
		}
		db.close();
	}

	// Corrupt game 0's ECO key at index record +0x80 to 0xffff (> 0xfa7f) and append.
	{
		mstl::string idxPath(root + ".2cbh");
		FILE* f = fopen(idxPath.c_str(), "r+b");
		EXPECT_TRUE(f != nullptr, "open .2cbh to patch ECO key");
		if (f)
		{
			unsigned char badEco[2] = { 0xff, 0xff };
			fseek(f, 192 + 0x80, SEEK_SET);
			fwrite(badEco, 1, 2, f);
			fclose(f);
		}

		mstl::vector<cb2::WriteGame> extra;
		extra.push_back(wg);
		EXPECT_TRUE(cb2::appendToDatabase(root, extra, &err),
		            "appendToDatabase must tolerate corrupted ECO key > 0xfa7f");

		util::Progress& progress = util::Progress::null();
		Database db(root + ".2cbh", sys::utf8::Codec::utf8(), permission::ReadOnly, progress);
		EXPECT_TRUE(db.countGames() == 2, "appended 2CBH database should have 2 games");
		EXPECT_TRUE(db.gameInfo(0).eco(variant::Normal) == Eco(), "corrupted ECO key must decode as empty ECO");
		db.close();
	}

	printf("PASS: test2cbhDuplicateNagsAndEco\n");
}

void testCbhDeepPushNoLeak()
{
	// 4-byte CBH header + 140 consecutive Token_Push bytes (0xdc -> MoveNumberLookup[0xdc] == 0xfe).
	// Exceeds nesting limit 128 and unwinds 128 frames cleanly via VarListGuard.
	std::vector<unsigned char> gbuf;
	gbuf.push_back(0x00);
	gbuf.push_back(0x00);
	gbuf.push_back(0x00);
	gbuf.push_back(144);
	for (int i = 0; i < 140; ++i)
		gbuf.push_back(0xdc);

	unsigned char abuf[1] = { 0 };
	util::ByteStream gStrm(gbuf.data(), gbuf.size());
	util::ByteStream aStrm(abuf, 0u);
	sys::utf8::Codec codec(sys::utf8::Codec::latin1());
	cbh::GameDecoder dec(gStrm, aStrm, codec, false);
	GameData data;

	bool caught = false;
	try
	{
		dec.doDecoding(data);
	}
	catch (IOException const& e)
	{
		caught = (e.errorType() == IOException::Corrupted);
	}
	EXPECT_TRUE(caught, "CBH >128 nested Token_Push must raise IOException::Corrupted without leak");
	printf("PASS: testCbhDeepPushNoLeak\n");
}

} // namespace

int main(int argc, char** argv)
{
	char tmpl[] = "/tmp/scidb-parser-bounds-XXXXXX";
	char* dir = (argc >= 2) ? argv[1] : mkdtemp(tmpl);
	if (!dir)
	{
		fprintf(stderr, "cannot create temp dir\n");
		return 2;
	}
	mstl::string tmpDir(dir);
	::mkdir(tmpDir.c_str(), 0700);

	TclInterpreter tcl;
	initializeStatics();

	test2cbhTreeDepthLimit();
	testCbvDecompressionBomb(tmpDir);
	testCbhAnnotationBounds();
	testSciDecoderUnterminatedTag();
	testSciNamebaseBounds(tmpDir);
	testNamebaseBulkRoundTrip(tmpDir);
	testCqlRayAndForAnyVariations(tmpDir);
	testPgnFinalCommentNoDuplicate();
	test2cbhDuplicateNagsAndEco(tmpDir);
	testCbhDeepPushNoLeak();

	if (argc < 2)
	{
		// Clean up temp files we created
		char cmd[512];
		snprintf(cmd, sizeof(cmd), "rm -rf '%s'", tmpDir.c_str());
		int rc = system(cmd);
		(void)rc;
	}

	if (g_failed)
	{
		fprintf(stderr, "FAILED: %d check(s)\n", g_failed);
		return 1;
	}
	printf("ALL PARSER BOUNDS TESTS PASSED\n");
	return 0;
}
