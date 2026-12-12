// ======================================================================
// Scidb Test Suite - C++ Backend Smoke Tests
// Keeps a small set of backend headers and APIs compileable.
// ======================================================================

#include "db/db_common.h"
#include "db/2cbh/cb2_eco.h"
#include "sys/sys_thread.h"
#include "sys/sys_utf8.h"
#include "mstl/m_string.h"

#include <tcl.h>
#include <atomic>
#include <cstring>
#include <iostream>

namespace tcl { namespace bits { Tcl_Interp* interp = nullptr; } }

namespace {

// Regression: adjacency is distance == 1. A previous implementation
// returned distance > 1, which is the opposite of adjacency and broke
// the endgame draw recognition in db_guess.cpp (king controls a square).
bool check_is_adjacent()
{
    using db::sq::ID;

    struct Case { ID a; ID b; bool expected; };
    Case const cases[] = {
        { db::sq::a1, db::sq::b1, true  },   // orthogonal
        { db::sq::a1, db::sq::a2, true  },   // orthogonal
        { db::sq::a1, db::sq::b2, true  },   // diagonal
        { db::sq::h8, db::sq::g7, true  },   // diagonal
        { db::sq::a1, db::sq::a1, false },   // same square is not adjacent
        { db::sq::a1, db::sq::c1, false },   // two files away
        { db::sq::a1, db::sq::a3, false },   // two ranks away
        { db::sq::a1, db::sq::b3, false },   // knight-like
    };

    for (Case const& c : cases)
    {
        if (db::sq::isAdjacent(c.a, c.b) != c.expected)
        {
            std::cerr << "FAIL: isAdjacent(" << int(c.a) << ", " << int(c.b)
                      << ") expected " << c.expected << std::endl;
            return false;
        }
    }
    return true;
}

void smoke_utf8()
{
    mstl::string ascii("hello");
    mstl::string nearMatch("hullo");

    unsigned count = sys::utf8::countChars(ascii);
    unsigned distance = sys::utf8::levenshteinDistance(ascii, nearMatch);

    (void)count;
    (void)distance;
}

void smoke_variant()
{
    db::variant::Type normal = db::variant::Normal;
    db::variant::Type threeCheck = db::variant::ThreeCheck;

    bool isNormal = db::variant::isNormalChess(normal);
    bool isMain = db::variant::isMainVariant(threeCheck);
    bool is960 = db::variant::isChess960(db::variant::Standard);

    (void)isNormal;
    (void)isMain;
    (void)is960;
}

void smoke_string()
{
    mstl::string value("  Hello  ");
    value.trim();
    sys::utf8::toLower(value.data());
}

bool check_cb2_eco_key()
{
    using namespace db::cb2;
    if (isValidEcoKey(0) || isValidEcoKey(1) || isValidEcoKey(127))
    {
        std::cerr << "FAIL: ecoKey < 128 must be invalid" << std::endl;
        return false;
    }
    if (!isValidEcoKey(128) || ecoBase(128) != 0)
    {
        std::cerr << "FAIL: ecoKey 128 must be A00" << std::endl;
        return false;
    }
    if (!isValidEcoKey(0xfa7f) || ecoBase(0xfa7f) != 499)
    {
        std::cerr << "FAIL: ecoKey 0xfa7f must be E99" << std::endl;
        return false;
    }
    if (isValidEcoKey(0xfa80) || isValidEcoKey(0xffff))
    {
        std::cerr << "FAIL: ecoKey > 0xfa7f must be invalid" << std::endl;
        return false;
    }
    char buf[16] = {};
    if (!formatEcoKey(128, buf, sizeof(buf)) || ::strcmp(buf, "A00") != 0)
    {
        std::cerr << "FAIL: formatEcoKey(128) expected A00, got " << buf << std::endl;
        return false;
    }
    if (formatEcoKey(0xffff, buf, sizeof(buf)))
    {
        std::cerr << "FAIL: formatEcoKey(0xffff) must return false" << std::endl;
        return false;
    }
    return true;
}

std::atomic<int> g_threadRuns(0);
void thread_worker_fn() { g_threadRuns.fetch_add(1); }

bool check_thread_lifecycle()
{
    // Unstarted thread construction/destruction must not touch uninitialized threadId.
    {
        sys::Thread unused;
        if (unused.isMainThread())
        {
            std::cerr << "FAIL: unstarted Thread reported as mainThread" << std::endl;
            return false;
        }
    }

    // Start, join, and restart on the same Thread object.
    {
        g_threadRuns.store(0);
        sys::Thread worker;
        if (!worker.start(sys::Thread::Runnable(&thread_worker_fn)))
        {
            std::cerr << "FAIL: Thread::start #1 failed" << std::endl;
            return false;
        }
        worker.join();
        if (!worker.start(sys::Thread::Runnable(&thread_worker_fn)))
        {
            std::cerr << "FAIL: Thread::start #2 failed" << std::endl;
            return false;
        }
        worker.join();
        if (g_threadRuns.load() != 2)
        {
            std::cerr << "FAIL: expected 2 worker runs, got " << g_threadRuns.load() << std::endl;
            return false;
        }
    }
    return true;
}

} // namespace

int main()
{
    smoke_utf8();
    smoke_variant();
    smoke_string();

    if (!check_is_adjacent() || !check_cb2_eco_key() || !check_thread_lifecycle())
    {
        std::cout << "FAIL: C++ backend tests" << std::endl;
        return 1;
    }

    std::cout << "PASS: C++ backend smoke tests compiled and ran" << std::endl;
    return 0;
}
