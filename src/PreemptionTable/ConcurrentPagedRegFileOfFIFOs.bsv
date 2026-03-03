package ConcurrentPagedRegFileOfFIFOs;

import Vector::*;
import RegFile::*;
import PagedRegFileOfFIFOs::*;   // re-use types + interface

// ============================================================================
// ConcurrentPagedRegFileOfFIFOs
//
// Drop-in replacement for mkPagedRegFileOfFIFOs that supports concurrent
// enq() and deq() on DIFFERENT logical FIFOs in the same cycle.
//
// ---- How it works ---------------------------------------------------------
//
// 1. Per-FIFO metadata (head_valid, not_empty, head_pages, read_offsets,
//    write_offsets) is stored in 2-port CRegs:
//      Port 0 = deq   (logically earlier — deq's changes visible to enq)
//      Port 1 = enq   (logically later)
//
// 2. Free-page management uses a CIRCULAR BUFFER instead of a stack.
//    Separate read and write pointers avoid the same-cycle RegFile
//    read-after-write hazard that a single-pointer stack would suffer:
//
//      free_pool[total_pages]  —  ring buffer of free page IDs
//      free_wr_idx  (CReg port 0) — deq/reclaim push freed pages here
//      free_rd_idx  (CReg port 1) — enq pops free pages here
//      free_count   (CReg port 0 = push, port 1 = pop)
//
//    Because deq writes to free_pool[wr_idx] and enq reads from
//    free_pool[rd_idx], they access DIFFERENT positions — no stale-read
//    hazard.  The CReg on free_count propagates deq's push (port 0) to
//    enq's non-empty check (port 1) in the same cycle.
//
// 3. Bulk storage, next_page links, and tail_pages remain plain RegFiles
//    (each has only one writer).
//
// 4. deq has NO extra implicit condition for page freeing (unlike the
//    bypass-register approach).  Pages are returned directly to the
//    circular free pool.
// ============================================================================

module mkConcurrentPagedRegFileOfFIFOs(PagedRegFileOfFIFOs#(num_fifos, total_pages, page_size, fifo_type))
    provisos (
        Bits#(fifo_type, fifo_type_sz),
        Add#(a__, 1, num_fifos),
        Add#(b__, 1, total_pages),
        Add#(c__, 1, page_size),
        Add#(d__, TLog#(total_pages), TLog#(TMul#(total_pages, page_size))),
        Add#(e__, TLog#(TAdd#(page_size, 1)), TLog#(TMul#(total_pages, page_size))),
        Add#(f__, TLog#(total_pages), TLog#(TAdd#(total_pages, 1)))
    );

    // ------------------------------------------------------------------
    // Bulk data storage (unchanged — enq writes, first reads)
    // ------------------------------------------------------------------
    RegFile#(SlotAddr#(total_pages, page_size), fifo_type) storage <- mkRegFileFull();
    RegFile#(PageID#(total_pages), PageID#(total_pages))   next_page <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Per-FIFO metadata — CRegs (port 0 = deq, port 1 = enq)
    // ------------------------------------------------------------------
    Vector#(num_fifos, Array#(Reg#(PageID#(total_pages))))     head_pages    <- replicateM(mkCReg(2, 0));
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))         tail_pages    <- mkRegFileFull();
    Vector#(num_fifos, Array#(Reg#(PageOffset#(page_size))))   read_offsets  <- replicateM(mkCReg(2, 0));
    Vector#(num_fifos, Array#(Reg#(PageOffset#(page_size))))   write_offsets <- replicateM(mkCReg(2, 0));

    Array#(Reg#(Vector#(num_fifos, Bool))) head_valid <- mkCReg(2, replicate(False));
    Array#(Reg#(Vector#(num_fifos, Bool))) not_empty  <- mkCReg(2, replicate(False));

    // ------------------------------------------------------------------
    // Free-page circular buffer
    //
    //   free_pool   — RegFile ring buffer of free PageIDs
    //   free_wr_idx — write pointer (port 0 = deq/reclaim push)
    //   free_rd_idx — read  pointer (port 1 = enq pop)
    //   free_count  — number of free pages (port 0 = push +1, port 1 = pop −1)
    //
    // Invariant: free_count = (free_wr_idx − free_rd_idx) mod capacity
    // The RegFile is sized to 2^TLog(total_pages) entries; we wrap the
    // indices explicitly at total_pages so non-power-of-2 sizes work.
    // ------------------------------------------------------------------
    RegFile#(PageID#(total_pages), PageID#(total_pages)) free_pool <- mkRegFileFull();

    Array#(Reg#(PageID#(total_pages)))    free_wr_idx <- mkCReg(2, 0);
    Array#(Reg#(PageID#(total_pages)))    free_rd_idx <- mkCReg(2, 0);
    Array#(Reg#(PageCount#(total_pages))) free_count  <- mkCReg(2, 0);

    // ------------------------------------------------------------------
    // Lazy clear reclamation (unchanged except CReg port for free pool)
    // ------------------------------------------------------------------
    Reg#(Vector#(num_fifos, Bool))                         clearing_active <- mkReg(replicate(False));
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))     clearing_head   <- mkRegFileFull();
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))     clearing_tail   <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Initialisation
    // ------------------------------------------------------------------
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(PageCount#(total_pages)) init_idx <- mkReg(0);

    rule do_init if (!initialized);
        PageID#(total_pages) page_id = truncate(init_idx);
        free_pool.upd(page_id, page_id);
        if (init_idx + 1 == fromInteger(valueOf(total_pages))) begin
            free_count[0] <= fromInteger(valueOf(total_pages));
            initialized   <= True;
        end
        init_idx <= init_idx + 1;
    endrule

    // ------------------------------------------------------------------
    // Helpers (declared before rules/methods that reference them)
    // ------------------------------------------------------------------
    function SlotAddr#(total_pages, page_size) computeSlotAddr(
            PageID#(total_pages) pg,
            PageOffset#(page_size) off);
        SlotAddr#(total_pages, page_size) base = extend(pg) * fromInteger(valueOf(page_size));
        return base + extend(off);
    endfunction

    function PageID#(total_pages) nextIdx(PageID#(total_pages) idx);
        if (idx + 1 == fromInteger(valueOf(total_pages)))
            return 0;
        else
            return idx + 1;
    endfunction

    // Pop a free page from the circular buffer (enq's allocation path).
    function ActionValue#(PageID#(total_pages)) allocatePage();
        actionvalue
            let pg = free_pool.sub(free_rd_idx[1]);
            free_rd_idx[1] <= nextIdx(free_rd_idx[1]);
            free_count[1]  <= free_count[1] - 1;
            return pg;
        endactionvalue
    endfunction

    // Push a freed page back into the circular buffer (deq's free path).
    function Action freePage(PageID#(total_pages) pg);
        action
            free_pool.upd(free_wr_idx[0], pg);
            free_wr_idx[0] <= nextIdx(free_wr_idx[0]);
            free_count[0]  <= free_count[0] + 1;
        endaction
    endfunction

    // ------------------------------------------------------------------
    // Background page reclamation for clear
    // Uses free_wr_idx[0] / free_count[0] — mutually exclusive with deq's
    // page-freeing path (both write free_pool.upd and free_wr_idx[0]).
    // ------------------------------------------------------------------
    for (Integer i = 0; i < valueOf(num_fifos); i = i + 1) begin
        rule reclaim_page if (initialized && clearing_active[i]);
            FifoID#(num_fifos) fid = fromInteger(i);
            let pg = clearing_head.sub(fid);
            let tl = clearing_tail.sub(fid);

            freePage(pg);

            let new_ca = clearing_active;
            if (pg == tl) begin
                new_ca[i] = False;
            end else begin
                clearing_head.upd(fid, next_page.sub(pg));
            end
            clearing_active <= new_ca;
        endrule
    end

    // ------------------------------------------------------------------
    // enq — CReg port 1 for metadata, port 1 for free pool pop
    // ------------------------------------------------------------------
    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token) if (initialized);
        let hv     = head_valid[1][fifo_sel];
        let wr_off = write_offsets[fifo_sel][1];

        if (!hv) begin
            let new_page <- allocatePage();

            head_pages[fifo_sel][1] <= new_page;
            tail_pages.upd(fifo_sel, new_page);

            storage.upd(computeSlotAddr(new_page, 0), token);
            write_offsets[fifo_sel][1] <= 1;
            read_offsets[fifo_sel][1]  <= 0;

            let new_hv = head_valid[1];
            new_hv[fifo_sel] = True;
            head_valid[1] <= new_hv;

            let new_ne = not_empty[1];
            new_ne[fifo_sel] = True;
            not_empty[1] <= new_ne;
        end
        else if (wr_off < fromInteger(valueOf(page_size))) begin
            let tail_pg = tail_pages.sub(fifo_sel);
            storage.upd(computeSlotAddr(tail_pg, truncate(wr_off)), token);
            write_offsets[fifo_sel][1] <= wr_off + 1;

            let new_ne = not_empty[1];
            new_ne[fifo_sel] = True;
            not_empty[1] <= new_ne;
        end
        else begin
            let old_tail = tail_pages.sub(fifo_sel);
            let new_page <- allocatePage();

            next_page.upd(old_tail, new_page);
            tail_pages.upd(fifo_sel, new_page);

            storage.upd(computeSlotAddr(new_page, 0), token);
            write_offsets[fifo_sel][1] <= 1;

            let new_ne = not_empty[1];
            new_ne[fifo_sel] = True;
            not_empty[1] <= new_ne;
        end
    endmethod

    // ------------------------------------------------------------------
    // deq — CReg port 0 for metadata, port 0 for free pool push
    // ------------------------------------------------------------------
    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel) if (initialized);
        let head_pg = head_pages[fifo_sel][0];
        let tail_pg = tail_pages.sub(fifo_sel);
        let rd_off  = read_offsets[fifo_sel][0];
        let wr_off  = write_offsets[fifo_sel][0];

        PageOffset#(page_size) next_rd = rd_off + 1;
        Bool is_single_page = (head_pg == tail_pg);

        if (next_rd == fromInteger(valueOf(page_size))) begin
            freePage(head_pg);
            read_offsets[fifo_sel][0] <= 0;

            if (is_single_page) begin
                let new_hv = head_valid[0];
                new_hv[fifo_sel] = False;
                head_valid[0] <= new_hv;

                let new_ne = not_empty[0];
                new_ne[fifo_sel] = False;
                not_empty[0] <= new_ne;

                write_offsets[fifo_sel][0] <= 0;
            end else begin
                head_pages[fifo_sel][0] <= next_page.sub(head_pg);
            end
        end
        else begin
            Bool becomes_empty = is_single_page && (next_rd == wr_off);

            if (becomes_empty) begin
                read_offsets[fifo_sel][0]  <= 0;
                write_offsets[fifo_sel][0] <= 0;

                let new_ne = not_empty[0];
                new_ne[fifo_sel] = False;
                not_empty[0] <= new_ne;
            end else begin
                read_offsets[fifo_sel][0] <= next_rd;
            end
        end
    endmethod

    // ------------------------------------------------------------------
    // first — pure read (scheduling-neutral)
    // ------------------------------------------------------------------
    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
        let head_pg = head_pages[fifo_sel][0];
        let rd_off  = read_offsets[fifo_sel][0];
        return storage.sub(computeSlotAddr(head_pg, truncate(rd_off)));
    endmethod

    // ------------------------------------------------------------------
    // notEmpty / notEmptyVector — port 0 (deq's view)
    // ------------------------------------------------------------------
    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[0][fifo_sel];
    endmethod

    method Bool notEmptyEnqView(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[1][fifo_sel];
    endmethod

    method Bit#(num_fifos) notEmptyVector();
        return pack(not_empty[0]);
    endmethod

    // ------------------------------------------------------------------
    // notFull — port 1 (enq's view, sees deq's freed pages via free_count)
    // ------------------------------------------------------------------
    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
        if (!head_valid[1][fifo_sel]) begin
            return free_count[1] > 0;
        end else begin
            let wr_off = write_offsets[fifo_sel][1];
            if (wr_off < fromInteger(valueOf(page_size))) begin
                return True;
            end else begin
                return free_count[1] > 0;
            end
        end
    endmethod

    // ------------------------------------------------------------------
    // clear — port 1 (same scheduling as enq)
    // ------------------------------------------------------------------
    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel) if (initialized);
        if (head_valid[1][fifo_sel]) begin
            let new_ca = clearing_active;
            new_ca[fifo_sel] = True;
            clearing_active <= new_ca;
            clearing_head.upd(fifo_sel, head_pages[fifo_sel][1]);
            clearing_tail.upd(fifo_sel, tail_pages.sub(fifo_sel));
        end

        let new_hv = head_valid[1];
        new_hv[fifo_sel] = False;
        head_valid[1] <= new_hv;

        let new_ne = not_empty[1];
        new_ne[fifo_sel] = False;
        not_empty[1] <= new_ne;

        read_offsets[fifo_sel][1]  <= 0;
        write_offsets[fifo_sel][1] <= 0;
    endmethod

    // ------------------------------------------------------------------
    method Bool is_ready();
        return initialized;
    endmethod

endmodule

endpackage
