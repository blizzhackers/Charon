#include "headers/navigation_fields.h"
#include "headers/melee_geometry.h"
#include "headers/contact_kernel.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <deque>
#include <limits>
#include <map>
#include <queue>
#include <stdexcept>
#include <tuple>
#include <utility>

namespace Pathing {
namespace {

constexpr double Infinity = std::numeric_limits<double>::infinity();
const double Diagonal = std::sqrt(2.0);
const int Directions[8][2] = { {1,0}, {-1,0}, {0,1}, {0,-1}, {1,1}, {1,-1}, {-1,1}, {-1,-1} };

size_t ValidateGrid(const Grid& grid) {
    if (grid.width < 0 || grid.height < 0 || (grid.width == 0) != (grid.height == 0) ||
        int64_t(grid.originX) + grid.width > INT32_MAX ||
        int64_t(grid.originY) + grid.height > INT32_MAX)
        throw std::invalid_argument("navigation field: invalid grid dimensions");
    const uint64_t cells = uint64_t(grid.width) * uint64_t(grid.height);
    if (cells > INT32_MAX)
        throw std::length_error("navigation field: grid exceeds indexed cell limit");
    if (grid.blocked.size() != cells)
        throw std::invalid_argument("navigation field: collision size does not match dimensions");
    return size_t(cells);
}

void ValidateSpeed(double speed) {
    if (!std::isfinite(speed) || speed <= 0)
        throw std::invalid_argument("navigation field: speed must be finite and positive");
}

void ValidateDelay(double delay) {
    if (!std::isfinite(delay) || delay < 0)
        throw std::invalid_argument("navigation field: source delay must be finite and nonnegative");
}

size_t SourceIndex(const Grid& grid, int x, int y) {
    if (!grid.Contains(x, y))
        throw std::invalid_argument("navigation field: source outside grid");
    return grid.Index(x, y);
}

template<class Visit>
void Neighbors(const Grid& grid, const std::vector<uint8_t>& occupied, size_t i, Visit visit) {
    const int x = int(i % grid.width), y = int(i / grid.width);
    const auto* blocked = grid.blocked.data();
    const auto* bodies = occupied.empty() ? nullptr : occupied.data();
    const auto open = [&](int cx, int cy) {
        if (cx < 0 || cy < 0 || cx >= grid.width || cy >= grid.height) return false;
        const size_t index = size_t(cy)*grid.width+cx;
        return !blocked[index] && (!bodies || !bodies[index]);
    };
    for (const auto& d : Directions) {
        const int nx = x + d[0], ny = y + d[1];
        if (!open(nx, ny)) continue;
        if (d[0] && d[1] && (!open(nx, y) || !open(x, ny))) continue;
        visit(size_t(ny) * grid.width + nx, d[0] && d[1] ? Diagonal : 1.0);
    }
}

Grid CollisionCopy(const Grid& input) {
    Grid grid;
    grid.originX = input.originX;
    grid.originY = input.originY;
    grid.width = input.width;
    grid.height = input.height;
    grid.blocked = input.blocked;
    return grid;
}

double Seconds(double distance, double speed) {
    if (distance == Infinity) return Infinity;
    const double seconds = distance / speed;
    if (!std::isfinite(seconds))
        throw std::overflow_error("navigation field: travel time cannot be represented");
    return seconds;
}

double DepartureBeforeStep(double nextDeparture, double fromDeadline, double toDeadline, double duration) {
    const double departure = (std::min)(nextDeparture-duration,(std::min)(fromDeadline,toDeadline)-duration);
    if (!std::isfinite(departure))
        throw std::overflow_error("retreat field: departure time cannot be represented");
    return departure;
}

}

struct NavigationFieldSearch::Impl {
    Grid grid;
    NavigationFields result;
    std::vector<size_t> pending;
    size_t scan = 0, head = 0;
    uint32_t component = 0;
    enum Phase { Components, Flood, ClearanceInit, Forward, Backward, Done } phase = Components;
    bool failed = false;

    explicit Impl(const Grid& input) : grid(CollisionCopy(input)) {
        result.component.assign(grid.blocked.size(),0);
        result.wallClearance.resize(grid.blocked.size());
        if (grid.blocked.empty()) phase = Done;
    }

    void Work() {
        const size_t cells = grid.blocked.size();
        if (phase == Flood) {
            Neighbors(grid, {}, pending[head++], [&](size_t next, double) {
                if (result.component[next]) return;
                result.component[next] = component;
                pending.push_back(next);
            });
            if (head == pending.size()) phase = Components;
            return;
        }
        if (phase == Components) {
            if (scan == cells) {
                phase = ClearanceInit;
                scan = 0;
            } else {
                const size_t i = scan++;
                if (!grid.blocked[i] && !result.component[i]) {
                    ++component;
                    pending.clear();
                    pending.push_back(i);
                    result.component[i] = component;
                    head = 0;
                    phase = Flood;
                }
                return;
            }
        }
        const size_t i = phase == Backward ? cells-1-scan : scan;
        const int x = int(i%grid.width), y = int(i/grid.width);
        if (phase == ClearanceInit) {
            result.wallClearance[i] = grid.blocked[i] ? 0.0 : double((std::min)({x+1, y+1, grid.width-x, grid.height-y}));
        } else {
            // Two chamfer passes measure geometry, not a path around walls.
            const bool backward = phase == Backward;
            for (const auto& d : Directions) {
                if ((!backward && (d[1] > 0 || (d[1] == 0 && d[0] > 0))) ||
                    (backward && (d[1] < 0 || (d[1] == 0 && d[0] < 0)))) continue;
                const int nx = x+d[0], ny = y+d[1];
                if (nx < 0 || ny < 0 || nx >= grid.width || ny >= grid.height) continue;
                const double candidate = result.wallClearance[size_t(ny)*grid.width+nx] + (d[0] && d[1] ? Diagonal : 1.0);
                result.wallClearance[i] = (std::min)(result.wallClearance[i], candidate);
            }
        }
        if (++scan == cells) {
            scan = 0;
            phase = phase == ClearanceInit ? Forward : phase == Forward ? Backward : Done;
        }
    }
};

NavigationFieldSearch::NavigationFieldSearch(const Grid& grid) {
    ValidateGrid(grid);
    impl = std::make_unique<Impl>(grid);
}

NavigationFieldSearch::~NavigationFieldSearch() = default;

bool NavigationFieldSearch::Step(size_t maxWork) {
    if (impl->failed) throw std::logic_error("navigation field: search failed");
    try {
        for (size_t work = 0; work < maxWork && impl->phase != Impl::Done; ++work) impl->Work();
        return impl->phase == Impl::Done;
    } catch (...) {
        impl->failed = true;
        throw;
    }
}

const NavigationFields& NavigationFieldSearch::Result() const {
    if (impl->failed || impl->phase != Impl::Done) throw std::logic_error("navigation field: search not complete");
    return impl->result;
}

NavigationFields BuildNavigationFields(const Grid& grid) {
    NavigationFieldSearch search(grid);
    while (!search.Step((std::numeric_limits<size_t>::max)())) {}
    return search.Result();
}

std::vector<double> PlayerArrivalTimes(const Grid& grid, Point start, double speed,
    const std::vector<uint8_t>& occupied) {
    const size_t cells = ValidateGrid(grid);
    ValidateSpeed(speed);
    if (!occupied.empty() && occupied.size() != cells)
        throw std::invalid_argument("navigation field: occupancy size does not match dimensions");
    SourceIndex(grid, start.x, start.y);
    Grid collision = CollisionCopy(grid);
    for (size_t i = 0; i < occupied.size(); ++i) collision.blocked[i] |= occupied[i] != 0;
    return MonsterArrivalTimes(collision, {{start.x,start.y,speed}});
}

struct RetreatSearch::Impl {
    std::shared_ptr<const Grid> gridOwner;
    std::shared_ptr<const std::vector<double>> deadlineOwner;
    std::shared_ptr<const std::vector<Point>> refugeOwner;
    std::shared_ptr<const std::vector<uint8_t>> occupiedOwner;
    const Grid& grid;
    const std::vector<double>& deadlines;
    const std::vector<Point>& refuges;
    const std::vector<uint8_t>& occupied;
    const double speed, horizon;
    const size_t cells;
    RetreatField result;
    std::vector<uint8_t> settled;
    std::vector<size_t> queries;
    enum Mark : uint8_t { Untouched, Offered, Settled };
    std::vector<uint8_t> marks; // Two bits per cell in query-limited mode.
    std::unique_ptr<double[]> lazyDeparture;
    std::unique_ptr<int32_t[]> lazyNext;
    size_t queriesLeft = 0;
    RetreatWork work;
    bool failed = false;
    struct Entry { double time; size_t cell; };
    struct Earlier {
        bool operator()(const Entry& a, const Entry& b) const {
            if (a.time != b.time) return a.time < b.time;
            return a.cell > b.cell;
        }
    };
    // Avoid copying the entire frontier during a single push.
    std::priority_queue<Entry, std::deque<Entry>, Earlier> queue;

    Impl(const Grid& grid, double speed, const std::vector<double>& deadlines,
        const std::vector<Point>& refuges, double horizon, const std::vector<uint8_t>& occupied,
        const std::optional<std::vector<Point>>& queryCells = std::nullopt)
        : grid(grid), deadlines(deadlines), refuges(refuges), occupied(occupied), speed(speed), horizon(horizon),
          cells(ValidateGrid(grid)) {
        ValidateSpeed(speed);
        if (!std::isfinite(horizon) || horizon <= 0)
            throw std::invalid_argument("retreat field: horizon must be finite and positive");
        if (deadlines.size() != cells || (!occupied.empty() && occupied.size() != cells))
            throw std::invalid_argument("retreat field: array size does not match dimensions");
        for (double deadline : deadlines)
            if (std::isnan(deadline) || deadline < 0)
                throw std::invalid_argument("retreat field: deadline must be nonnegative");
        for (const auto& refuge : refuges) SourceIndex(grid, refuge.x, refuge.y);
        if (queryCells) {
            if (queryCells->empty() || queryCells->size() > 128)
                throw std::invalid_argument("retreat field: query cells must have 1..128 entries");
            queries.reserve(queryCells->size());
            for (const auto& point : *queryCells) {
                if (!grid.Contains(point.x,point.y)) throw std::invalid_argument("retreat query cell is outside snapshot");
                queries.push_back(grid.Index(point.x,point.y));
            }
            std::sort(queries.begin(),queries.end());
            queries.erase(std::unique(queries.begin(),queries.end()),queries.end());
            for (size_t i : queries) if (!grid.blocked[i] && (occupied.empty() || !occupied[i])) ++queriesLeft;
            if (queriesLeft) {
                marks.assign((cells+3)/4,0);
                // Default-initialize scalar arrays without writing their values.
                // An Offered or Settled mark means both values were written.
                lazyDeparture.reset(new double[cells]);
                lazyNext.reset(new int32_t[cells]);
            }
        } else {
            result.latestDeparture.reserve(cells);
            result.next.reserve(cells);
            settled.reserve(cells);
        }
    }

    bool Limited() const { return !queries.empty(); }

    Mark CellMark(size_t cell) const {
        return marks.empty() ? Untouched : Mark((marks[cell/4] >> (2*(cell%4))) & 3);
    }

    void SetMark(size_t cell, Mark mark) {
        const size_t shift = 2*(cell%4);
        auto& byte = marks[cell/4];
        byte = uint8_t((byte & ~(3u << shift)) | (unsigned(mark) << shift));
    }

    RetreatCell Label(size_t cell) const {
        if (!Limited()) return {result.latestDeparture[cell],result.next[cell]};
        if (CellMark(cell) == Untouched) return {-Infinity,-1};
        return {lazyDeparture[cell],lazyNext[cell]};
    }

    void Offer(size_t cell, double time, int32_t next) {
        if (Limited()) {
            lazyDeparture[cell] = time;
            lazyNext[cell] = next;
            SetMark(cell,Offered);
        } else {
            result.latestDeparture[cell] = time;
            result.next[cell] = next;
        }
        queue.push({time,cell});
    }

    bool IsSettled(size_t cell) const { return Limited() ? CellMark(cell) == Settled : settled[cell] != 0; }

    void Seed(const Point& refuge) {
        const size_t cell = grid.Index(refuge.x, refuge.y);
        if (grid.blocked[cell] || (!occupied.empty() && occupied[cell]) || Label(cell).next != -1) return;
        Offer(cell,(std::min)(deadlines[cell],horizon),int32_t(cell));
    }
    void Pop() {
        const Entry entry = queue.top();
        queue.pop();
        ++work.queuePops;
        if (IsSettled(entry.cell) || entry.time != Label(entry.cell).latestDeparture) {
            ++work.stalePops;
            return;
        }
        if (Limited()) {
            SetMark(entry.cell,Settled);
            if (std::binary_search(queries.begin(),queries.end(),entry.cell) && --queriesLeft == 0) return;
        } else settled[entry.cell] = 1;
        Neighbors(grid, occupied, entry.cell, [&](size_t next, double distance) {
            if (IsSettled(next)) return;
            const double duration = Seconds(distance, speed);
            const double candidate = DepartureBeforeStep(entry.time,deadlines[next],deadlines[entry.cell],duration);
            if (candidate <= Label(next).latestDeparture) return;
            Offer(next,candidate,int32_t(entry.cell));
        });
    }

    bool Done() const {
        if (Limited() && queriesLeft == 0) return true;
        return (Limited() || work.cells == cells) && work.refuges == refuges.size() && queue.empty();
    }

    void Advance() {
        if (!Limited() && work.cells < cells) {
            result.latestDeparture.push_back(-Infinity);
            result.next.push_back(-1);
            settled.push_back(0);
            ++work.cells;
        } else if (work.refuges < refuges.size()) {
            Seed(refuges[work.refuges]);
            ++work.refuges;
        } else Pop();
    }
};

RetreatSearch::RetreatSearch(std::shared_ptr<const Grid> grid, double speed,
    std::shared_ptr<const std::vector<double>> deadlines, std::shared_ptr<const std::vector<Point>> refuges,
    double horizon, std::shared_ptr<const std::vector<uint8_t>> occupied, std::optional<std::vector<Point>> queryCells) {
    if (!grid || !deadlines || !refuges) throw std::invalid_argument("retreat field: missing input snapshot");
    static const std::vector<uint8_t> empty;
    impl = std::make_unique<Impl>(*grid, speed, *deadlines, *refuges, horizon, occupied ? *occupied : empty, queryCells);
    impl->gridOwner = std::move(grid);
    impl->deadlineOwner = std::move(deadlines);
    impl->refugeOwner = std::move(refuges);
    impl->occupiedOwner = std::move(occupied);
}

RetreatSearch::RetreatSearch(const Grid& grid, double speed, const std::vector<double>& deadlines,
    const std::vector<Point>& refuges, double horizon, const std::vector<uint8_t>& occupied)
    : impl(std::make_unique<Impl>(grid, speed, deadlines, refuges, horizon, occupied)) {}

RetreatSearch::~RetreatSearch() = default;

bool RetreatSearch::Step(size_t maxWork) {
    if (impl->failed) throw std::logic_error("retreat field: search failed");
    try {
        for (size_t work = 0; work < maxWork && !impl->Done(); ++work) impl->Advance();
        return impl->Done();
    } catch (...) {
        impl->failed = true;
        throw;
    }
}

RetreatWork RetreatSearch::Work() const { return impl->work; }

RetreatCell RetreatSearch::Sample(size_t cell) const {
    if (impl->failed || !impl->Done()) throw std::logic_error("retreat field: search not complete");
    if (cell >= impl->cells || (!impl->queries.empty() &&
        !std::binary_search(impl->queries.begin(),impl->queries.end(),cell)))
        throw std::invalid_argument("retreat sample cell was not requested");
    return impl->Label(cell);
}

const RetreatField& RetreatSearch::Result() const & {
    if (impl->failed || !impl->Done()) throw std::logic_error("retreat field: search not complete");
    if (!impl->queries.empty()) throw std::logic_error("retreat field: limited search only supports samples");
    return impl->result;
}

RetreatField RetreatSearch::Result() && {
    static_cast<const RetreatSearch&>(*this).Result();
    return std::move(impl->result);
}

RetreatField LatestRetreatDepartures(const Grid& grid, double speed,
    const std::vector<double>& deadlines, const std::vector<Point>& refuges,
    double horizon, const std::vector<uint8_t>& occupied) {
    RetreatSearch search(grid, speed, deadlines, refuges, horizon, occupied);
    while (!search.Step((std::numeric_limits<size_t>::max)())) {}
    return std::move(search).Result();
}

struct MonsterArrivalSearch::Impl {
    struct Label { double time, speed; };
    struct Entry { double time, speed; size_t cell; };
    struct Later {
        bool operator()(const Entry& a, const Entry& b) const {
            if (a.time != b.time) return a.time > b.time;
            return a.speed < b.speed;
        }
    };
    Grid grid;
    std::vector<double> times;
    std::vector<std::vector<Label>> labels;
    std::priority_queue<Entry, std::vector<Entry>, Later> queue;
    bool complete = false, failed = false;

    Impl(const Grid& input, const std::vector<ArrivalSource>& sources) : grid(CollisionCopy(input)) {
        times.assign(grid.blocked.size(), Infinity);
        labels.resize(grid.blocked.size());
        for (const auto& source : sources) {
            const size_t cell = grid.Index(source.x, source.y);
            if (!grid.blocked[cell]) Offer(cell, source.delay, source.speed);
        }
        complete = queue.empty();
    }

    void Offer(size_t cell, double time, double speed) {
        auto& frontier = labels[cell];
        Label* entries = frontier.data();
        const size_t count = frontier.size();
        for (size_t i = 0; i < count; ++i)
            if (entries[i].time <= time && entries[i].speed >= speed) return;
        // Earlier AND faster remains better along every common continuation.
        size_t kept = 0;
        for (size_t i = 0; i < count; ++i)
            if (!(time <= entries[i].time && speed >= entries[i].speed)) entries[kept++] = entries[i];
        frontier.resize(kept);
        frontier.push_back({time, speed});
        times[cell] = (std::min)(times[cell], time);
        queue.push({time, speed, cell});
    }

    void Pop() {
        const Entry entry = queue.top();
        queue.pop();
        const auto& frontier = labels[entry.cell];
        const Label* entries = frontier.data();
        const size_t count = frontier.size();
        bool current = false;
        for (size_t i = 0; i < count; ++i) {
            if (entries[i].time == entry.time && entries[i].speed == entry.speed) {
                current = true;
                break;
            }
        }
        if (!current) return;
        Neighbors(grid, {}, entry.cell, [&](size_t next, double cost) {
            const double candidate = entry.time + Seconds(cost, entry.speed);
            if (!std::isfinite(candidate))
                throw std::overflow_error("navigation field: travel time cannot be represented");
            Offer(next, candidate, entry.speed);
        });
    }
};

void MonsterArrivalSearch::ValidateInputs(const Grid& grid, const ArrivalSource* sources, size_t count) {
    ValidateGrid(grid);
    for (size_t i = 0; i < count; ++i) {
        const auto& source = sources[i];
        ValidateSpeed(source.speed);
        ValidateDelay(source.delay);
        SourceIndex(grid, source.x, source.y);
    }
}

MonsterArrivalSearch::MonsterArrivalSearch(const Grid& grid, const std::vector<ArrivalSource>& sources) {
    ValidateInputs(grid,sources.data(),sources.size());
    impl = std::make_unique<Impl>(grid, sources);
}

MonsterArrivalSearch::~MonsterArrivalSearch() = default;

bool MonsterArrivalSearch::Step(size_t maxQueuePops) {
    if (impl->failed) throw std::logic_error("navigation field: search failed");
    try {
        for (size_t pops = 0; pops < maxQueuePops && !impl->queue.empty(); ++pops) impl->Pop();
        impl->complete = impl->queue.empty();
        return impl->complete;
    } catch (...) {
        impl->failed = true;
        throw;
    }
}

const std::vector<double>& MonsterArrivalSearch::Result() const {
    if (impl->failed || !impl->complete) throw std::logic_error("navigation field: search not complete");
    return impl->times;
}

std::vector<double> MonsterArrivalTimes(const Grid& grid, const std::vector<ArrivalSource>& sources) {
    MonsterArrivalSearch search(grid, sources);
    while (!search.Step((std::numeric_limits<size_t>::max)())) {}
    return search.Result();
}

struct ContactArrivalSearch::Impl {
    struct Profile { int sizeX, range; std::vector<Detail::ContactSpan> spans; };
    struct Group { size_t profile; std::vector<ArrivalSource> sources; };
    Grid grid;
    int playerSizeX;
    std::vector<Profile> profiles;
    std::vector<Group> groups;
    std::vector<double> times;
    std::unique_ptr<MonsterArrivalSearch> center;
    ContactArrivalWork work;
    size_t profileIndex = 0, kernelIndex = 0, groupIndex = 0, spanIndex = 0;
    int x = 0, y = 0, firstX = 0, lastX = 0, lastY = 0, nextCandidate = 0;
    std::array<int,81> deque; // At most one insertion per source column in a row.
    size_t head = 0, tail = 0;
    enum Phase { Kernels, StartGroup, Flood, StartSpan, StartRow, Window, Done } phase = Kernels;
    bool failed = false;

    Impl(const Grid& input, const std::vector<ContactArrivalSource>& inputSources, int size)
        : grid(CollisionCopy(input)), playerSizeX(size), times(grid.blocked.size(),Infinity) {
        std::map<std::pair<int,int>,size_t> profileIndices;
        std::map<std::tuple<int,int,double>,size_t> groupIndices;
        for (const auto& source : inputSources) {
            if (grid.blocked[grid.Index(source.x,source.y)]) continue;
            const auto key = std::make_pair(source.sizeX,source.resolvedRange);
            const auto inserted = profileIndices.emplace(key,profiles.size());
            if (inserted.second) profiles.push_back({source.sizeX,source.resolvedRange,{}});
            const auto group = groupIndices.emplace(std::make_tuple(source.sizeX,source.resolvedRange,source.speed),groups.size());
            if (group.second) groups.push_back({inserted.first->second,{}});
            groups[group.first->second].sources.push_back({source.x,source.y,source.speed,source.delay});
        }
        if (groups.empty()) phase = Done;
    }

    void NextGroup() {
        if (++groupIndex == groups.size()) phase = Done;
        else phase = StartGroup;
    }
    void One() {
        ++work.total;
        if (phase == Kernels) {
            auto& profile = profiles[profileIndex];
            const int width = 2*grid.width-1, height = 2*grid.height-1;
            const int dx = int(kernelIndex%width)-(grid.width-1);
            const int dy = int(kernelIndex/width)-(grid.height-1);
            ++work.kernelTests;
            if (MeleeGeometry::BasicGeometryInRange({0,0,profile.sizeX},{dx,dy,playerSizeX},profile.range,3)) {
                const size_t before = profile.spans.size();
                Detail::AdmitContactOffset(profile.spans,dx,dy);
                work.kernelSpans += profile.spans.size()-before;
                ++work.kernelOffsets;
            }
            if (++kernelIndex == size_t(width)*height) {
                kernelIndex = 0;
                if (++profileIndex == profiles.size()) phase = StartGroup;
            }
            return;
        }
        if (phase == StartGroup) {
            ++work.groupInitializations;
            center.reset();
            center = std::make_unique<MonsterArrivalSearch>(grid,groups[groupIndex].sources);
            phase = Flood;
            return;
        }
        if (phase == Flood) {
            // Every nonempty unblocked group starts with a queue entry; transition
            // immediately on completion, so Step(1) always consumes one pop.
            ++work.queuePops;
            if (center->Step(1)) { spanIndex = 0; phase = StartSpan; }
            return;
        }
        const auto& spans = profiles[groups[groupIndex].profile].spans;
        if (phase == StartSpan) {
            ++work.spanTransitions;
            if (spanIndex == spans.size()) { NextGroup(); return; }
            const auto& span = spans[spanIndex];
            firstX = (std::max)(0,span.dxMin);
            lastX = (std::min)(grid.width-1,grid.width-1+span.dxMax);
            y = (std::max)(0,span.dy);
            lastY = (std::min)(grid.height-1,grid.height-1+span.dy);
            phase = StartRow;
            return;
        }
        const auto& span = spans[spanIndex];
        if (phase == StartRow) {
            ++work.rowTransitions;
            head = tail = 0;
            x = firstX;
            nextCandidate = (std::max)(0,x-span.dxMax);
            phase = Window;
            return;
        }
        const int left = (std::max)(0,x-span.dxMax);
        const int right = (std::min)(grid.width-1,x-span.dxMin);
        const size_t sourceRow = size_t(y-span.dy)*grid.width;
        const auto& arrivals = center->Result();
        if (head < tail && deque[head] < left) {
            ++work.dequeExpiries;
            ++head;
            return;
        }
        if (nextCandidate <= right) {
            if (head < tail && arrivals[sourceRow+deque[tail-1]] >= arrivals[sourceRow+nextCandidate]) {
                ++work.dequePops;
                --tail;
                return;
            }
            ++work.candidateInsertions;
            deque[tail++] = nextCandidate++;
            return;
        }
        ++work.contactComparisons;
        const size_t target = size_t(y)*grid.width+x;
        times[target] = (std::min)(times[target],head < tail ? arrivals[sourceRow+deque[head]] : Infinity);
        if (++x > lastX) {
            if (++y > lastY) { ++spanIndex; phase = StartSpan; }
            else phase = StartRow;
        }
    }
};

void ContactArrivalSearch::ValidateInputs(const Grid& grid,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX) {
    ValidateGrid(grid);
    if (grid.width > 81 || grid.height > 81 || sources.size() > 128)
        throw std::length_error("contact arrival: snapshot/source bound exceeded");
    if (playerSizeX < 0 || playerSizeX > 127)
        throw std::invalid_argument("contact arrival: player sizeX must be 0..127");
    for (const auto& source : sources) {
        ValidateSpeed(source.speed);
        ValidateDelay(source.delay);
        SourceIndex(grid,source.x,source.y);
        if (source.sizeX < 0 || source.sizeX > 127 || source.resolvedRange < 0 || source.resolvedRange > 254)
            throw std::invalid_argument("contact arrival: invalid ordinary melee size/range");
    }
}

ContactArrivalSearch::ContactArrivalSearch(const Grid& grid,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX) {
    ValidateInputs(grid,sources,playerSizeX);
    impl = std::make_unique<Impl>(grid,sources,playerSizeX);
}
ContactArrivalSearch::~ContactArrivalSearch() = default;
bool ContactArrivalSearch::Step(size_t maxWork) {
    if (impl->failed) throw std::logic_error("contact arrival: search failed");
    try {
        for (size_t used = 0; used < maxWork && impl->phase != Impl::Done; ++used) impl->One();
        return impl->phase == Impl::Done;
    } catch (...) {
        impl->failed = true;
        throw;
    }
}
const std::vector<double>& ContactArrivalSearch::Result() const {
    if (impl->failed || impl->phase != Impl::Done) throw std::logic_error("contact arrival: search not complete");
    return impl->times;
}
const ContactArrivalWork& ContactArrivalSearch::Work() const { return impl->work; }

namespace {

bool FinishLocalContacts(ContactArrivalSearch& contact, size_t& work, WorkDeadline::Token deadline) {
    constexpr size_t Quantum = 128;
    while (work && !deadline.Expired()) {
        const auto before = contact.Work().total;
        const bool done = contact.Step((std::min)(work,Quantum));
        work -= size_t(contact.Work().total-before);
        if (done) break;
    }
    return work && !deadline.Expired();
}

}

ContactRetreatStatus EvaluateContactRetreatLeg(const Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX, Point anchor, double speed,
    const Point* leg, size_t count, double horizon, size_t maxWork, WorkDeadline::Token deadline,
    ContactRetreatLegResult& result) {
    using Status = ContactRetreatStatus;
    if (!maxWork || deadline.Expired()) return Status::Budget;
    const auto cells = ValidateGrid(grid);
    ValidateSpeed(speed);
    if (grid.width > 25 || grid.height > 25 || sources.size() > 8 || occupied.size() != cells ||
        !leg || !count || count > MaxSafeLegCells || !std::isfinite(horizon) || horizon <= 0)
        throw std::invalid_argument("contact retreat leg: invalid local bounds");
    if (sources.empty()) return Status::NoRefuge;
    auto previous = anchor;
    if (!grid.Passable(anchor.x,anchor.y) || occupied[grid.Index(anchor.x,anchor.y)]) return Status::DifferentLeg;
    double travel = 0;
    std::array<double,MaxSafeLegCells> durations{};
    std::array<size_t,MaxSafeLegCells+1> route{};
    ContactRetreatLegResult solved{};
    route[0] = grid.Index(anchor.x,anchor.y);
    solved.contactProfile[0].cell = anchor;
    for (size_t i = 0; i < count; ++i) {
        const auto at = leg[i];
        const auto dx = std::abs(int64_t(at.x)-previous.x), dy = std::abs(int64_t(at.y)-previous.y);
        if (at == anchor || dx > 1 || dy > 1 || (!dx && !dy) || !grid.Contains(at.x,at.y))
            return Status::DifferentLeg;
        route[i+1] = grid.Index(at.x,at.y);
        if (std::find(route.begin(),route.begin()+i+1,route[i+1]) != route.begin()+i+1)
            return Status::DifferentLeg;
        Neighbors(grid,occupied,route[i],[&](size_t next, double distance) {
            if (next == route[i+1]) durations[i] = Seconds(distance,speed);
        });
        if (durations[i] <= 0) return Status::DifferentLeg;
        travel += durations[i];
        solved.contactProfile[i+1] = {at,travel,0};
        previous = at;
    }

    ContactArrivalSearch contact(grid,sources,playerSizeX);
    if (!FinishLocalContacts(contact,maxWork,deadline)) return Status::Budget;
    const auto& arrivals = contact.Result();
    const auto refuge = leg[count-1];
    const size_t start = grid.Index(anchor.x,anchor.y), end = grid.Index(refuge.x,refuge.y);
    if ((std::min)(arrivals[end],horizon) <= (std::min)(arrivals[start],horizon)+travel)
        return Status::NoRefuge;

    if (maxWork < count) return Status::Budget;
    double latest = (std::min)(arrivals[end],horizon);
    for (size_t i=count; i>0; --i)
        latest = DepartureBeforeStep(latest,arrivals[route[i-1]],arrivals[route[i]],durations[i-1]);
    solved.latestDeparture = latest;
    solved.pointCount = count+1;
    for (size_t i = 0; i < solved.pointCount; ++i)
        solved.contactProfile[i].contactSeconds = (std::min)(arrivals[route[i]],horizon);
    if (deadline.Expired()) return Status::Budget;
    result = solved;
    return Status::Complete;
}

namespace {

void ValidateContactLegQuery(const ContactLegQuery& query, Point anchor, size_t maxWork) {
    if (!(std::abs(query.startX) <= 65535 && std::abs(query.startY) <= 65535 &&
        std::isfinite(query.horizonSeconds) && query.horizonSeconds > 0 &&
        query.lockSeconds >= 0 && query.lockSeconds <= query.horizonSeconds &&
        query.count && query.count <= MaxContactLegs && maxWork <= 65536))
        throw std::invalid_argument("contact legs: invalid start, time, work or endpoint count");
    if (std::floor(query.startX) != anchor.x || std::floor(query.startY) != anchor.y)
        throw std::invalid_argument("contact legs: start must be in the captured anchor cell");
    constexpr int Radius = int(MaxSafeLegCells), Side = 2*Radius+1;
    std::array<bool,Side*Side> seen{};
    for (size_t i = 0; i < query.count; ++i) {
        const Point at = query.endpoints[i];
        const int64_t dx = int64_t(at.x)-anchor.x, dy = int64_t(at.y)-anchor.y;
        if (!(at.x >= -65535 && at.x <= 65535 && at.y >= -65535 && at.y <= 65535) ||
            std::abs(dx) > Radius || std::abs(dy) > Radius || (!dx && !dy) ||
            (dx && dy && std::abs(dx) != std::abs(dy)))
            throw std::invalid_argument("contact legs: endpoint must be 1..4 cardinal or diagonal coordinate steps");
        auto& used = seen[size_t((dy+Radius)*Side+dx+Radius)];
        if (used) throw std::invalid_argument("contact legs: duplicate endpoint");
        used = true;
    }
}

double NextRayCrossing(int cell, int goal, double start, double delta, int step) {
    return cell == goal ? Infinity : (double(cell)+(step > 0 ? 1 : 0)-start)/delta;
}

ContactLeg SweepContactLeg(const Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<double>& contact, const ContactLegQuery& query, Point anchor,
    Point endpoint, double arrival, size_t& work) {
    const double dx = (endpoint.x+0.5)-query.startX, dy = (endpoint.y+0.5)-query.startY;
    const int stepX = dx > 0 ? 1 : -1, stepY = dy > 0 ? 1 : -1;
    const auto open = [&](Point cell) {
        if (!work) throw WorkDeadline::Exhausted{};
        --work;
        return grid.Passable(cell.x,cell.y) && !occupied[grid.Index(cell.x,cell.y)];
    };
    Point cell = anchor;
    double enter = 0, exposed = 0;
    // Each iteration crosses a grid line toward the endpoint. Positive-length
    // intervals use the actual crossing order, even near a collision tie.
    while (!(cell == endpoint)) {
        const double tx = NextRayCrossing(cell.x,endpoint.x,query.startX,dx,stepX);
        const double ty = NextRayCrossing(cell.y,endpoint.y,query.startY,dy,stepY);
        const double leave = (std::min)(tx,ty)*arrival;
        const double deadline = contact[grid.Index(cell.x,cell.y)];
        exposed += (std::max)(0.0,(std::min)(leave,query.lockSeconds)-(std::max)(enter,deadline));
        enter = leave;
        // Treat crossings within a few rounding units as tied for collision.
        // A true tie has no dwell time in either orthogonal side cell.
        constexpr double TieTolerance = 4*std::numeric_limits<double>::epsilon();
        if (std::abs(tx-ty) <= TieTolerance &&
            (!open({cell.x+stepX,cell.y}) || !open({cell.x,cell.y+stepY}))) return {};
        if (tx <= ty) cell.x += stepX;
        if (ty <= tx) cell.y += stepY;
        if (!open(cell)) return {};
    }
    const double deadline = (std::min)(contact[grid.Index(endpoint.x,endpoint.y)],query.horizonSeconds);
    // Occupancy of the final cell starts before reaching its center and
    // continues through the modeled hold.
    exposed += (std::max)(0.0,query.lockSeconds-(std::max)(enter,deadline));
    return {true,arrival,(std::min)(exposed,query.lockSeconds),deadline};
}

}

ContactLegStatus EvaluateContactLegs(const Grid& grid, const std::vector<uint8_t>& occupied,
    const std::vector<ContactArrivalSource>& sources, int playerSizeX, Point anchor, double speed,
    const ContactLegQuery& query, size_t maxWork, WorkDeadline::Token deadline, ContactLegBatch& result) {
    using Status = ContactLegStatus;
    ValidateContactLegQuery(query,anchor,maxWork);
    if (!maxWork || deadline.Expired()) return Status::Budget;
    const auto cells = ValidateGrid(grid);
    if (grid.width > 25 || grid.height > 25 || sources.size() > 8 || occupied.size() != cells ||
        !grid.Passable(anchor.x,anchor.y) || occupied[grid.Index(anchor.x,anchor.y)])
        return Status::Unsupported;
    if (sources.empty()) return Status::NoSources;
    for (const auto& source : sources)
        if (!grid.Passable(source.x,source.y)) return Status::Unsupported;
    ValidateSpeed(speed);
    ContactArrivalSearch search(grid,sources,playerSizeX);
    size_t work = maxWork;
    if (!FinishLocalContacts(search,work,deadline)) return Status::Budget;
    const auto& contact = search.Result();
    ContactLegBatch solved{};
    --work; // Anchor observation shared by holding and every ray.
    solved.heldContactSeconds = (std::max)(0.0,query.lockSeconds-contact[grid.Index(anchor.x,anchor.y)]);
    try {
        for (size_t i = 0; i < query.count; ++i) {
            deadline.Check();
            const Point endpoint = query.endpoints[i];
            const double length = std::hypot(endpoint.x+0.5-query.startX,endpoint.y+0.5-query.startY);
            const double arrival = length/speed;
            if (!std::isfinite(arrival)) return Status::Unsupported;
            solved.legs[i] = SweepContactLeg(grid,occupied,contact,query,anchor,endpoint,arrival,work);
        }
        deadline.Check();
    } catch (const WorkDeadline::Exhausted&) {
        return Status::Budget;
    }
    solved.workUsed = maxWork-work;
    result = solved;
    return Status::Complete;
}

}
