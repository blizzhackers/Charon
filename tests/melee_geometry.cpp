#include "headers/melee_geometry.h"
#include <cassert>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <random>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {

using MeleeGeometry::Body;
using MeleeGeometry::Distance;
using MeleeGeometry::BasicGeometryInRange;

// Independent literal reference transcribed from 0x6EB180 and the native branch
// sequence; no production table/helper is shared with this oracle.
int64_t Reference(Body a, Body b) {
    const int table[64] = {
        -1,-1,-1,0,2,4,6,8, -1,-1,0,1,2,4,6,8,
        -1,0,0,2,3,5,7,8, 0,1,2,2,4,5,7,8,
        2,2,3,4,5,6,7,9, 4,4,5,5,6,7,8,9,
        6,6,7,7,7,8,10,10, 8,8,8,8,9,9,10,11,
    };
    int64_t x = int64_t(a.x)-b.x, y = int64_t(a.y)-b.y;
    if (x < 0) x = -x;
    if (y < 0) y = -y;
    if (x <= 7 && y <= 7 && a.sizeX <= 3 && b.sizeX <= 3) {
        int result = table[y*8+x];
        if (result < 0) return 0;
        if (a.sizeX == 3) --result;
        else if (b.sizeX == 3) --result;
        if (result < 0) result = 0;
        if (a.sizeX <= 1) return result+1;
        if (b.sizeX <= 1) return result+1;
        return result;
    }
    const int removed = (a.sizeX >> 1)+(b.sizeX >> 1);
    x -= removed;
    y -= removed;
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x > y) return x+x+y;
    return y+y+x;
}

template<class Exception, class F>
void Throws(F fn) {
    bool caught = false;
    try { fn(); } catch (const Exception&) { caught = true; }
    assert(caught);
}

void CheckTableAndSizes() {
    for (int sizeA = 0; sizeA <= 127; ++sizeA) {
        for (int sizeB = 0; sizeB <= 127; ++sizeB) {
            for (int y = 0; y < 8; ++y) {
                for (int x = 0; x < 8; ++x) {
                    const Body a = {0,0,sizeA}, b = {x,y,sizeB};
                    const int64_t expected = Reference(a,b);
                    assert(Distance(a,b) == expected);
                    assert(Distance(b,a) == expected);
                    assert(Distance(a,{y,x,sizeB}) == expected);
                }
            }
        }
    }
}

void CheckNativeExamples() {
    const Body player = {0,0,2};
    assert(Distance(player,{3,0,2}) == 0);
    assert(Distance(player,{3,1,2}) == 1);
    assert(Distance(player,{4,3,2}) == 4);
    assert(BasicGeometryInRange(player,{3,1,2},0,0));
    assert(!BasicGeometryInRange(player,{4,0,2},0,0));
    assert(BasicGeometryInRange(player,{4,0,2},0,1));
    assert(!BasicGeometryInRange(player,{4,2,2},0,1));
    assert(BasicGeometryInRange(player,{5,0,2},0,3));
    assert(BasicGeometryInRange(player,{4,3,2},0,3));
    assert(!BasicGeometryInRange(player,{5,2,2},0,3));
    assert(!BasicGeometryInRange(player,{4,4,2},0,3));
    assert(BasicGeometryInRange({0,0,3},{4,4,2},0,3));
    assert(Distance({0,0,0},{2,0,1}) == 0); // Negative table entry returns before small-size adjustment.
    assert(Distance({0,0,3},{3,0,0}) == 1); // Clamp precedes the <=1-size addition.
    assert(Distance(player,{7,0,2}) == 8);
    assert(Distance(player,{8,0,2}) == 12); // Native fallback begins at exactly eight.
    assert(Distance(player,{8,8,2}) == 18);
    assert(Distance({0,0,4},{7,0,2}) == 8); // Size four selects fallback even in the short window.
    assert(Distance({-100,-200,2},{-96,-197,2}) == 4);
    assert(Distance({-96,-197,2},{-100,-200,2}) == 4);
    assert(Distance({-10,30,3},{20,-10,2}) == Reference({-10,30,3},{20,-10,2}));
    assert(BasicGeometryInRange(player,player,0,0));
}

void CheckRandomReference() {
    std::mt19937 random(0x114D);
    std::uniform_int_distribution<int32_t> coordinate(-512,512), fullCoordinate(
        (std::numeric_limits<int32_t>::min)(),(std::numeric_limits<int32_t>::max)());
    std::uniform_int_distribution<int> size(0,127), range(0,254), extension(0,3);
    for (int i = 0; i < 5000; ++i) {
        const Body a = {coordinate(random),coordinate(random),size(random)};
        const Body b = {coordinate(random),coordinate(random),size(random)};
        const int64_t expected = Reference(a,b);
        assert(Distance(a,b) == expected);
        const int r = range(random), extra = extension(random);
        const bool inRange = expected == 0 ? true : expected <= int64_t(r)+1+extra;
        assert(BasicGeometryInRange(a,b,r,extra) == inRange);
    }
    int overflowed = 0, represented = 0;
    for (int i = 0; i < 2000; ++i) {
        const Body a = {fullCoordinate(random),fullCoordinate(random),size(random)};
        const Body b = {fullCoordinate(random),fullCoordinate(random),size(random)};
        const int64_t expected = Reference(a,b);
        if (expected > (std::numeric_limits<int32_t>::max)()) {
            Throws<std::overflow_error>([&] { Distance(a,b); });
            ++overflowed;
        } else {
            assert(Distance(a,b) == expected);
            ++represented;
        }
    }
    assert(overflowed > 0 && represented > 0);
}

void CheckSteps() {
    using namespace MeleeGeometry;
    Strike s{{100,100,2},0,8,1};
    auto one = Evade(103.5,100.5,2,14.1,&s,1);
    assert(one.holding == 1 && one.count > 0);
    assert(one.steps[0].frames == 6 && one.steps[0].gain == 1 - 6/25.0);
    auto same = CompareLeg(103.5,100.5,2,14.1,&s,1,103,100);
    assert(same.holding == 1 && same.moving == 1 && !same.introduced);
    auto toward = CompareLeg(107.5,100.5,2,14.1,&s,1,98,100);
    assert(toward.holding == 0 && toward.moving == 1 && toward.introduced);
    Throws<std::invalid_argument>([&]{ CompareLeg(0,0,2,14.1,&s,1,-1,2); });
    Throws<std::invalid_argument>([&]{ CompareLeg(0,0,2,14.1,&s,1,0,65536); });
    s.frames = 1;
    assert(!Evade(103.5,100.5,2,14.1,&s,1).count);
    s.frames = 8;
    s.seconds = .01;
    assert(!Evade(103.5,100.5,2,14.1,&s,1).count);
    s.seconds = 1;
    assert(!Evade(128,100,2,14.1,&s,1).count);
    assert(!Evade(1,0,2,14.1,nullptr,0).count);
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,0,&s,1); });
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,14.1,&s,MaxStrikes+1); });
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,14.1,nullptr,1); });
    Throws<std::invalid_argument>([&]{ Evade(65536,0,2,14.1,&s,1); });
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,std::numeric_limits<double>::quiet_NaN(),&s,1); });
    s.frames = 17;
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,14.1,&s,1); });
    s.frames = 16;
    s.seconds = std::numeric_limits<double>::infinity();
    Throws<std::invalid_argument>([&]{ Evade(0,0,2,14.1,&s,1); });

    // Enumerate every destination separately with the literal game table.
    // Check completeness too: no omitted cell can outrank a returned one.
    std::mt19937 rng(93276);
    for (int trial = 0; trial < 300; ++trial) {
        const double x = 92 + (rng()%1000)*.001, y = 83 + (rng()%1000)*.001;
        const double speed = 8 + (rng()%144)*.1;
        const int n = 1+rng()%MaxStrikes;
        Strike blows[MaxStrikes];
        bool inside[MaxStrikes];
        double exposure = 0;
        int end = 0;
        for (int i = 0; i < n; ++i) {
            Strike& b = blows[i];
            b = {{int(86+rng()%13), int(77+rng()%13),int(1+rng()%3)},int(rng()%3),int(1+rng()%16),double(1+rng()%12)};
            inside[i] = Reference(b.attacker,{92,83,2}) <= b.range+4;
            if (inside[i]) { exposure += b.seconds; end = (std::max)(end,b.frames); }
        }
        auto found = Evade(x,y,2,speed,blows,n);
        assert(found.holding == exposure);
        int matches = 0, eligible = 0;
        for (int row = 75; row <= 91; ++row) for (int col = 84; col <= 100; ++col) {
            if (row == 83 && col == 92) continue;
            double dx = col+.5-x, dy = row+.5-y;
            const double r = std::sqrt(dx*dx + dy*dy);
            int frames = int(std::ceil(25*r/speed));
            double cost = 0;
            bool added = false;
            for (int i = 0; i < n; ++i) {
                bool hit = false;
                for (int late : {0,1}) {
                    const auto& b = blows[i];
                    double u = (std::min)(1., (b.frames-late)*speed/(25*r));
                    hit |= Reference(b.attacker,{int(x+dx*u),int(y+dy*u),2}) <= b.range+4;
                }
                if (hit && !inside[i]) added = true;
                if (hit) cost += blows[i].seconds;
            }
            const auto leg = CompareLeg(x,y,2,speed,blows,n,col,row);
            assert(leg.holding == exposure && leg.moving == cost && leg.introduced == added);
            if (frames > end || added) continue;
            const double gain = exposure-cost-frames/25.;
            if (gain <= 0) continue;
            ++eligible;
            bool seen = false;
            for (int k = 0; k < found.count; ++k) {
                const auto& each = found.steps[k];
                if (each.x != col || each.y != row) continue;
                assert(!seen && each.frames == frames && each.gain == gain && each.exposure == cost);
                if (k) assert(found.steps[k-1].gain >= gain);
                seen = true;
                ++matches;
            }
            if (!seen) assert(found.count == MaxSteps && found.steps[MaxSteps-1].gain >= gain);
        }
        assert(matches == found.count && matches == (std::min)(MaxSteps,eligible));
    }
}

void CheckValidationAndBounds() {
    const Body point = {0,0,0};
    for (int size : {-1,128,(std::numeric_limits<int32_t>::min)(),(std::numeric_limits<int32_t>::max)()}) {
        Throws<std::invalid_argument>([&] { Distance({0,0,size},point); });
        Throws<std::invalid_argument>([&] { Distance(point,{0,0,size}); });
        Throws<std::invalid_argument>([&] { BasicGeometryInRange({0,0,size},point,0,0); });
    }
    for (int range : {-1,255,1000})
        Throws<std::invalid_argument>([&] { BasicGeometryInRange(point,point,range,0); });
    for (int extension : {-1,4,1000})
        Throws<std::invalid_argument>([&] { BasicGeometryInRange(point,point,0,extension); });
    assert(Distance(point,{1073741823,1,0}) == (std::numeric_limits<int32_t>::max)());
    Throws<std::overflow_error>([&] { Distance(point,{1073741824,0,0}); });
    const int32_t low = (std::numeric_limits<int32_t>::min)(), high = (std::numeric_limits<int32_t>::max)();
    Throws<std::overflow_error>([&] { Distance({low,low,0},{high,high,0}); });
    Throws<std::overflow_error>([&] { BasicGeometryInRange({low,0,0},{high,0,0},254,3); });
    assert(Distance({low,high,127},{low+1,high-1,127}) == 0);
}

}

int main() {
    CheckTableAndSizes();
    CheckNativeExamples();
    CheckRandomReference();
    CheckSteps();
    CheckValidationAndBounds();
}
