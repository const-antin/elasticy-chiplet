"""Executable reference for hybrid transport ownership and endpoint lifetime.

Atomic control transactions are an explicit abstraction: this does not model
control FIFO capacity, handoff-message races, per-hop data latency, or BSV
scheduling. Tokens accepted at the source remain in flight until arrive().
Those abstractions must be tested independently in RTL, not inferred here.
"""
from collections import deque
from dataclasses import dataclass, field


class ProtocolError(RuntimeError):
    pass


def require(condition, message):
    if not condition:
        raise ProtocolError(message)


@dataclass(frozen=True)
class Token:
    connection: tuple
    epoch: int
    seq: int
    mode: str
    payload: tuple


class LocalCredits:
    """Hop credits with allocation epochs; data drain is independently certified."""
    def __init__(self, capacity):
        require(capacity > 0, 'positive local capacity required')
        self.capacity = capacity
        self.available = capacity
        self.owner = None
        self.epoch = 0

    def bind(self, owner):
        require(self.owner is None, 'VC already owned')
        self.epoch += 1
        self.owner = owner
        self.available = self.capacity
        return self.epoch

    def send(self, owner, epoch):
        require((owner, epoch) == (self.owner, self.epoch), 'wrong VC owner')
        require(self.available > 0, 'local credit stall')
        self.available -= 1

    def give_back(self, epoch):
        if self.owner is None or epoch != self.epoch:
            return False
        require(self.available < self.capacity, 'duplicate local credit')
        self.available += 1
        return True

    def release(self, owner, epoch, *, data_empty):
        require((owner, epoch) == (self.owner, self.epoch), 'stale release')
        require(data_empty, 'cannot release nonempty VC')
        self.owner = None


@dataclass
class Bank:
    owners: list
    epochs: list


class Fabric:
    def __init__(self, private_vcs=3, destination_depth=24, window=14):
        require(private_vcs >= 0 and destination_depth > 0 and window >= 0,
                'invalid capacity')
        self.private_vcs = private_vcs
        self.destination_depth = destination_depth
        self.window = min(window, destination_depth)
        self.banks = {}
        self.waiters = {}
        self.connections = {}
        self.sources = {}
        self.destinations = {}
        self.generations = {}
        self.scheduler_events = []
        self.clock = 0

    @staticmethod
    def path(source, target):
        x, y = source[:2]
        tx, ty = target[:2]
        result = []
        while x != tx:
            step = 1 if tx > x else -1
            x += step
            result.append((x, y, 'W' if step == 1 else 'E'))
        while y != ty:
            step = 1 if ty > y else -1
            y += step
            result.append((x, y, 'N' if step == 1 else 'S'))
        return result

    def open(self, source, target):
        require(source not in self.sources, 'source port still live')
        self.clock += 1
        generation = self.generations.get(source, 0) + 1
        self.generations[source] = generation
        c = Connection(self, source, target, generation, self.clock)
        self.connections[c.key] = c
        self.sources[source] = c.key
        self.scheduler_events.append(('initial_request', c.key))
        return c

    def _owns_complete_path(self, c):
        expected = self.path(c.source, c.target)
        if len(c.allocations) != len(expected):
            return False
        for resource, allocation in zip(expected, c.allocations):
            hop, vc, epoch = allocation
            bank = self.banks.get(hop)
            if (hop != resource or bank is None or not 0 <= vc < len(bank.owners) or
                    (bank.owners[vc], bank.epochs[vc]) != (c.key, epoch)):
                return False
        return True

    def ready(self, c):
        require(c.mode not in ('CLOSED', 'CLOSING'), 'closed endpoint')
        physical = c.target[:3]
        previous = self.destinations.get(physical)
        if previous is not None and previous != c.key:
            old = self.connections[previous]
            require(old.mode == 'CLOSED' and not old.queue,
                    'destination activation has not retired')
        self.destinations[physical] = c.key
        c.endpoint_ready = True
        c.issue_grants()

    def _unqueue(self, c):
        if c.waiting_at is not None:
            self.waiters[c.waiting_at].remove(c.key)
            c.waiting_at = None

    def attempt(self, c):
        require(c.mode in ('OPENING', 'E2E'), 'invalid setup state')
        self._unqueue(c)
        c.attempts += 1
        initial = c.mode == 'OPENING'
        tentative = []
        for hop in self.path(c.source, c.target):
            bank = self.banks.setdefault(hop, Bank([None] * self.private_vcs,
                                                   [0] * self.private_vcs))
            older = any(self.connections[key].age < c.age
                        for key in self.waiters.get(hop, []))
            free = next((i for i, owner in enumerate(bank.owners) if owner is None), None)
            if free is None or older:
                for resource, vc, _ in tentative:
                    self.banks[resource].owners[vc] = None
                c.waiting_at = hop
                self.waiters.setdefault(hop, []).append(c.key)
                c.mode = 'E2E'
                c.issue_grants()
                return False
            bank.epochs[free] += 1
            bank.owners[free] = c.key
            tentative.append((hop, free, bank.epochs[free]))
        c.allocations = tentative
        if initial:
            c.mode = 'PRIVATE'
        else:
            c.promote()
        return True

    def wake(self, resource):
        # No full-path availability query. Snapshot prevents a failed attempt's
        # own rollback from repeatedly waking it within this service pass.
        keys = sorted(tuple(self.waiters.get(resource, [])),
                      key=lambda key: self.connections[key].age)
        for key in keys:
            c = self.connections[key]
            if c.waiting_at == resource and None in self.banks[resource].owners:
                self.attempt(c)

    def release(self, c):
        require(c.mode == 'CLOSED', 'release before closure')
        require(not c.inflight, 'release with in-flight data')
        if c.closing_from == 'PRIVATE':
            require(self._owns_complete_path(c), 'incomplete private path')
        resources = []
        for hop, vc, epoch in c.allocations:
            bank = self.banks[hop]
            require((bank.owners[vc], bank.epochs[vc]) == (c.key, epoch), 'stale allocation')
            bank.owners[vc] = None
            resources.append(hop)
        c.allocations = []
        for hop in resources:
            self.wake(hop)

    def check(self):
        for c in self.connections.values():
            require(0 <= len(c.queue) + c.reserved <= self.destination_depth,
                    'destination overcommit')
            require(c.arrived <= c.last_seq, 'arrival past admission')
            require(c.sent_total <= c.grant_total, 'E2E overgrant')
            require(sum(c.key in q for q in self.waiters.values()) ==
                    int(c.waiting_at is not None), 'duplicate/lost waiter')
            if (c.mode in ('PRIVATE', 'FENCE') or
                    (c.mode == 'CLOSING' and c.closing_from == 'PRIVATE')):
                require(self._owns_complete_path(c), 'incomplete private path')
            for hop, vc, epoch in c.allocations:
                bank = self.banks[hop]
                require((bank.owners[vc], bank.epochs[vc]) == (c.key, epoch), 'wrong owner')
        for hop, bank in self.banks.items():
            for vc, owner in enumerate(bank.owners):
                if owner is not None:
                    require((hop, vc, bank.epochs[vc]) in self.connections[owner].allocations,
                            'leaked allocation')


@dataclass
class Connection:
    fabric: Fabric
    source: tuple
    target: tuple
    generation: int
    age: int
    mode: str = 'OPENING'
    endpoint_ready: bool = False
    allocations: list = field(default_factory=list)
    waiting_at: object = None
    attempts: int = 0
    closing_from: object = None
    epoch: int = 0
    grant_total: int = 0
    latest_grant: int = 0
    sent_total: int = 0
    reserved: int = 0
    last_seq: int = -1
    arrived: int = -1
    fence_boundary: int = -1
    queue: deque = field(default_factory=deque)
    inflight: dict = field(default_factory=dict)

    @property
    def key(self):
        return self.source, self.target, self.generation

    def issue_grants(self):
        if self.mode == 'E2E' and self.endpoint_ready:
            extra = max(0, self.fabric.window - len(self.queue) - self.reserved)
            self.reserved += extra
            self.grant_total += extra
            self.receive_grant(self.epoch, self.grant_total)

    def receive_grant(self, epoch, total):
        if epoch == self.epoch and self.mode in ('E2E', 'FENCE'):
            require(total <= self.grant_total, 'grant not issued by destination')
            self.latest_grant = max(self.latest_grant, total)

    def admit(self, payload):
        require(self.endpoint_ready, 'endpoint not ready')
        require(self.mode in ('PRIVATE', 'E2E'), 'admission frozen')
        if self.mode == 'E2E':
            require(self.sent_total < self.latest_grant, 'E2E grant stall')
            self.sent_total += 1
        self.last_seq += 1
        token = Token(self.key, self.epoch, self.last_seq, self.mode, payload)
        self.inflight[token.seq] = token
        if payload[0] == 'Tag_EndToken':
            self.close()
        return token

    def arrive(self, token):
        require(token.connection == self.key and token.epoch == self.epoch,
                'stale/wrong connection data')
        require(self.mode != 'CLOSED', 'data after drain')
        require(token.seq == self.arrived + 1, 'reordered/duplicate data')
        require(self.inflight.get(token.seq) == token, 'unadmitted data')
        if token.mode == 'E2E':
            require(self.reserved > 0, 'unreserved E2E arrival')
        else:
            require(len(self.queue) + self.reserved < self.fabric.destination_depth,
                    'private destination backpressure')
        require(len(self.queue) < self.fabric.destination_depth, 'destination overflow')
        if token.mode == 'E2E':
            self.reserved -= 1
        self.queue.append(token.payload)
        self.arrived = token.seq
        del self.inflight[token.seq]

    def consume(self):
        require(bool(self.queue), 'empty destination')
        payload = self.queue.popleft()
        self.issue_grants()
        return payload

    def promote(self):
        require(self.mode == 'E2E', 'invalid promotion')
        require(self.waiting_at is None, 'queued connection cannot promote')
        require(self.fabric._owns_complete_path(self), 'incomplete private path')
        self.mode = 'FENCE'
        self.fence_boundary = self.last_seq

    def fence_ack(self):
        require(self.mode == 'FENCE', 'unexpected fence ack')
        require(self.arrived == self.fence_boundary, 'fence before old data arrival')
        require(not self.inflight, 'source pipeline not drained')
        self.reserved = 0
        self.epoch += 1
        self.mode = 'PRIVATE'

    def close(self):
        require(self.mode in ('PRIVATE', 'E2E'), 'invalid close state')
        self.fabric._unqueue(self)
        self.closing_from = self.mode
        self.mode = 'CLOSING'

    def close_ack(self):
        require(self.mode == 'CLOSING', 'unexpected close ack')
        require(self.arrived == self.last_seq and not self.inflight,
                'close before complete arrival')
        self.reserved = 0
        self.mode = 'CLOSED'
        del self.fabric.sources[self.source]
        self.fabric.release(self)
