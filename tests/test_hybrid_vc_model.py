"""Adversarial transport contracts; this model is not a cycle/RTL proof."""
from dataclasses import replace
import random
import unittest

from tests.hybrid_vc_model import Fabric, ProtocolError, LocalCredits


class HybridVCModelTest(unittest.TestCase):
    def connection(self, fabric, source=(0, 0, 0), target=(2, 1, 0, 17), ready=True):
        connection = fabric.open(source, target)
        fabric.attempt(connection)
        if ready:
            fabric.ready(connection)
        return connection

    def test_private_path_can_use_different_indices_and_source_port(self):
        f = Fabric(private_vcs=2)
        # Occupy bank 0 only on the first hop using an unrelated connection.
        blocker = self.connection(f, source=(0, 0, 3), target=(1, 0, 1, 8))
        c = self.connection(f, source=(0, 0, 2))
        self.assertEqual(c.mode, 'PRIVATE')
        self.assertEqual([vc for _, vc, _ in c.allocations], [1, 0, 0])
        self.assertEqual(c.source[2], 2)
        self.assertNotEqual(c.key, blocker.key)

    def test_failed_setup_rolls_back_first_middle_and_last_hop(self):
        for blocker_source, blocker_target in [
            ((0, 0, 1), (1, 0, 1, 8)),
            ((1, 0, 1), (2, 0, 1, 8)),
            ((2, 0, 1), (2, 1, 1, 8)),
        ]:
            with self.subTest(blocker=blocker_source):
                f = Fabric(private_vcs=1)
                self.connection(f, blocker_source, blocker_target)
                c = self.connection(f)
                self.assertEqual(c.mode, 'E2E')
                self.assertEqual(c.allocations, [])
                self.assertIsNotNone(c.waiting_at)
                self.assertFalse(any(owner == c.key for bank in f.banks.values() for owner in bank.owners))
                f.check()

    def test_initial_mode_does_not_bypass_endpoint_readiness(self):
        f = Fabric()
        c = self.connection(f, ready=False)
        self.assertEqual(c.mode, 'PRIVATE')
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_Data', 0))
        f.ready(c)
        self.assertEqual(c.admit(('Tag_Data', 0)).seq, 0)

    def test_mode_response_with_zero_grants(self):
        f = Fabric(private_vcs=0, window=0)
        c = self.connection(f)
        self.assertEqual(c.mode, 'E2E')
        self.assertEqual(c.grant_total, 0)
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_Data', 0))

    def test_real_destination_reservations_survive_in_flight(self):
        f = Fabric(private_vcs=0, destination_depth=2, window=2)
        c = self.connection(f)
        a, b = c.admit(('Tag_Data', 0)), c.admit(('Tag_Data', 1))
        self.assertEqual(c.reserved, 2)
        c.arrive(a)
        self.assertEqual((len(c.queue), c.reserved), (1, 1))
        c.arrive(b)
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_Data', 2))
        self.assertEqual(c.consume(), ('Tag_Data', 0))
        self.assertEqual(c.grant_total, 3)
        c.admit(('Tag_Data', 2))
        f.check()

    def test_duplicate_and_stale_grants_do_not_create_credits(self):
        f = Fabric(private_vcs=0, destination_depth=2, window=2)
        c = self.connection(f)
        c.receive_grant(c.epoch, 2)
        c.receive_grant(c.epoch, 2)
        c.receive_grant(c.epoch - 1, 1000)
        c.admit(('Tag_Data', 0))
        c.admit(('Tag_Data', 1))
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_Data', 2))

    def test_local_oldest_waiter_promotes_after_release(self):
        f = Fabric(private_vcs=1)
        blocker = self.connection(f, target=(1, 0, 0, 7))
        old = self.connection(f, source=(0, 0, 1), target=(1, 0, 1, 8))
        young = self.connection(f, source=(0, 0, 2), target=(1, 0, 2, 9))
        initial_events = list(f.scheduler_events)
        blocker.close()
        blocker.close_ack()
        self.assertEqual(old.mode, 'FENCE')
        self.assertEqual(young.mode, 'E2E')
        self.assertEqual(f.scheduler_events, initial_events)
        self.assertEqual(f.scheduler_events.count(('initial_request', old.key)), 1)
        self.assertEqual(old.attempts, 2)
        f.check()

    def test_release_rejects_live_or_inflight_connection(self):
        live = self.connection(Fabric(private_vcs=1), target=(1, 0, 0, 7))
        live_allocation = list(live.allocations)
        with self.assertRaises(ProtocolError):
            live.fabric.release(live)
        self.assertEqual(live.allocations, live_allocation)

        inflight = self.connection(Fabric(private_vcs=1), target=(1, 0, 0, 7))
        inflight.admit(('Tag_Data', 0))
        inflight.mode = 'CLOSED'
        inflight_allocation = list(inflight.allocations)
        with self.assertRaises(ProtocolError):
            inflight.fabric.release(inflight)
        self.assertEqual(inflight.allocations, inflight_allocation)

    def test_check_rejects_incomplete_live_private_paths(self):
        for state in ('PRIVATE', 'FENCE', 'CLOSING'):
            with self.subTest(state=state):
                f = Fabric(private_vcs=1)
                if state == 'PRIVATE':
                    c = self.connection(f, target=(1, 0, 0, 7))
                else:
                    blocker = self.connection(f, target=(1, 0, 0, 7))
                    c = self.connection(f, source=(0, 0, 1), target=(1, 0, 1, 8))
                    blocker.close(); blocker.close_ack()
                    if state == 'CLOSING':
                        c.fence_ack()
                        c.close()
                hop, vc, _ = c.allocations.pop()
                f.banks[hop].owners[vc] = None
                with self.assertRaises(ProtocolError):
                    f.check()

    def test_empty_same_tile_private_path_is_complete(self):
        f = Fabric(private_vcs=0)
        c = self.connection(f, source=(1, 1, 0), target=(1, 1, 1, 7))
        self.assertEqual(c.mode, 'PRIVATE')
        self.assertEqual(c.allocations, [])
        f.check()
        c.close(); c.close_ack()
        f.check()

    def test_public_promote_rejects_queued_or_incomplete_path(self):
        queued = self.connection(Fabric(private_vcs=0))
        with self.assertRaises(ProtocolError):
            queued.promote()

        incomplete = self.connection(Fabric(private_vcs=0))
        incomplete.fabric._unqueue(incomplete)
        with self.assertRaises(ProtocolError):
            incomplete.promote()

    def test_pending_request_moves_to_new_blocker_and_keeps_age(self):
        f = Fabric(private_vcs=1)
        a = self.connection(f, source=(0, 0, 0), target=(1, 0, 0, 1))
        b = self.connection(f, source=(1, 0, 0), target=(2, 0, 0, 2))
        c = self.connection(f, source=(0, 0, 1), target=(2, 0, 1, 3))
        first, age = c.waiting_at, c.age
        a.close(); a.close_ack()
        self.assertNotEqual(c.waiting_at, first)
        self.assertEqual(c.age, age)
        self.assertEqual(c.allocations, [])
        b.close(); b.close_ack()
        self.assertEqual(c.mode, 'FENCE')
        f.check()

    def promotion(self):
        f = Fabric(private_vcs=1, window=4, destination_depth=4)
        blocker = self.connection(f, target=(1, 0, 1, 8))
        c = self.connection(f, source=(0, 0, 1), target=(1, 0, 0, 17))
        return f, blocker, c

    def test_fence_waits_for_admitted_pipeline_tokens_not_consumption(self):
        f, blocker, c = self.promotion()
        a, b = c.admit(('Tag_Data', 0)), c.admit(('Tag_Data', 1))
        blocker.close(); blocker.close_ack()
        self.assertEqual(c.mode, 'FENCE')
        with self.assertRaises(ProtocolError):
            c.fence_ack()
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_Data', 2))
        c.arrive(a); c.arrive(b)
        c.fence_ack()
        self.assertEqual(c.reserved, 0)
        c.receive_grant(0, 999)
        d = c.admit(('Tag_Data', 2)); c.arrive(d)
        self.assertEqual([c.consume(), c.consume(), c.consume()],
                         [('Tag_Data', 0), ('Tag_Data', 1), ('Tag_Data', 2)])
        f.check()

    def test_empty_fence_and_close_need_no_phantom_token(self):
        f, blocker, c = self.promotion()
        blocker.close(); blocker.close_ack()
        c.fence_ack()
        c.close(); c.close_ack()
        self.assertEqual(c.mode, 'CLOSED')
        f.check()

    def test_close_waits_for_end_arrival_and_preserves_destination(self):
        f = Fabric()
        c = self.connection(f)
        a = c.admit(('Tag_Data', 5))
        end = c.admit(('Tag_EndToken',))
        with self.assertRaises(ProtocolError):
            c.close_ack()
        with self.assertRaises(ProtocolError):
            f.open(c.source, c.target)
        c.arrive(a); c.arrive(end); c.close_ack()
        self.assertEqual(c.mode, 'CLOSED')
        next_c = f.open(c.source, c.target)
        self.assertNotEqual(next_c.key, c.key)
        f.attempt(next_c)
        with self.assertRaises(ProtocolError):
            f.ready(next_c)
        self.assertEqual(c.consume(), ('Tag_Data', 5))
        self.assertEqual(c.consume(), ('Tag_EndToken',))
        f.ready(next_c)

    def test_end_before_promotion_cancels_waiter(self):
        f, blocker, c = self.promotion()
        end = c.admit(('Tag_EndToken',))
        blocker.close(); blocker.close_ack()
        self.assertEqual(c.mode, 'CLOSING')
        c.arrive(end); c.close_ack()
        self.assertFalse(any(c.key in waiters for waiters in f.waiters.values()))
        f.check()

    def test_end_after_fence_is_ordered_private_data(self):
        f, blocker, c = self.promotion()
        a = c.admit(('Tag_Data', 0))
        blocker.close(); blocker.close_ack()
        with self.assertRaises(ProtocolError):
            c.admit(('Tag_EndToken',))
        c.arrive(a); c.fence_ack()
        end = c.admit(('Tag_EndToken',))
        self.assertEqual((end.seq, end.mode), (1, 'PRIVATE'))
        c.arrive(end); c.close_ack()
        self.assertEqual([c.consume(), c.consume()], [('Tag_Data', 0), ('Tag_EndToken',)])

    def test_reordering_duplicate_and_stale_arrival_are_errors(self):
        f = Fabric(private_vcs=0)
        c = self.connection(f)
        a, b = c.admit(('Tag_Data', 0)), c.admit(('Tag_Data', 1))
        wrong_epoch = replace(a, epoch=a.epoch + 1)
        with self.assertRaises(ProtocolError):
            c.arrive(wrong_epoch)
        with self.assertRaises(ProtocolError):
            c.arrive(b)
        c.arrive(a)
        with self.assertRaises(ProtocolError):
            c.arrive(a)
        c.arrive(b)
        c.close(); c.close_ack()
        with self.assertRaises(ProtocolError):
            c.arrive(a)

    def test_private_backpressure_never_demotes(self):
        f = Fabric(destination_depth=1)
        c = self.connection(f)
        a, b = c.admit(('Tag_Data', 0)), c.admit(('Tag_Data', 1))
        c.arrive(a)
        with self.assertRaises(ProtocolError):
            c.arrive(b)
        self.assertEqual(c.mode, 'PRIVATE')
        c.consume(); c.arrive(b)

    def test_randomized_arrival_fence_close_preserves_payloads(self):
        for seed in range(25):
            rng = random.Random(seed)
            f, blocker, c = self.promotion()
            admitted, delivered = [], []
            count = 0
            released = False
            for cycle in range(500):
                if not released and cycle >= 5 and rng.randrange(3) == 0:
                    blocker.close(); blocker.close_ack(); released = True
                if c.mode == 'FENCE' and c.arrived == c.fence_boundary:
                    c.fence_ack()
                if count < 20 and c.mode in ('E2E', 'PRIVATE') and rng.randrange(2):
                    if c.mode == 'PRIVATE' or c.sent_total < c.latest_grant:
                        admitted.append(c.admit(('Tag_Data', count))); count += 1
                if admitted and len(c.queue) < f.destination_depth and rng.randrange(2):
                    c.arrive(admitted.pop(0))
                if c.queue and rng.randrange(2):
                    delivered.append(c.consume())
                f.check()
                if len(delivered) == 20:
                    break
            self.assertEqual(delivered, [('Tag_Data', n) for n in range(20)], seed)
            c.close(); c.close_ack(); f.check()

    def test_local_credit_reuse_rejects_old_owner(self):
        credits = LocalCredits(2)
        epoch = credits.bind('a')
        credits.send('a', epoch); credits.send('a', epoch)
        with self.assertRaises(ProtocolError):
            credits.send('a', epoch)
        credits.release('a', epoch, data_empty=True)
        new_epoch = credits.bind('b')
        credits.send('b', new_epoch)
        self.assertFalse(credits.give_back(epoch))
        self.assertEqual(credits.available, 1)
        self.assertTrue(credits.give_back(new_epoch))
        self.assertEqual(credits.available, 2)
        with self.assertRaises(ProtocolError):
            credits.give_back(new_epoch)


if __name__ == '__main__':
    unittest.main()
