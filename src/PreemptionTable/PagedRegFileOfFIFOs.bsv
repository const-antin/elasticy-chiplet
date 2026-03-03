package PagedRegFileOfFIFOs;

import Vector::*;
import RegFile::*;

// ============================================================================
// PagedRegFileOfFIFOs
//
// A pool of logical FIFOs backed by a shared page pool.  Each page holds
// `page_size` elements.  Pages are dynamically allocated from a free-page
// stack and chained into per-FIFO singly-linked lists.
//
// Parameters:
//   num_fifos   – number of logical FIFOs
//   total_pages – total pages in the shared pool
//   page_size   – elements per page  (e.g. 4 = "a couple tiles")
//   fifo_type   – element type stored in each FIFO
// ============================================================================

typedef UInt#(TLog#(total_pages))                    PageID#(numeric type total_pages);
typedef UInt#(TLog#(num_fifos))                      FifoID#(numeric type num_fifos);
typedef UInt#(TLog#(TMul#(total_pages, page_size)))  SlotAddr#(numeric type total_pages, numeric type page_size);
typedef UInt#(TLog#(TAdd#(page_size, 1)))            PageOffset#(numeric type page_size);
typedef UInt#(TLog#(TAdd#(total_pages, 1)))          PageCount#(numeric type total_pages);

interface PagedRegFileOfFIFOs#(
    numeric type num_fifos,
    numeric type total_pages,
    numeric type page_size,
    type fifo_type);

    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token);
    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel);
    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);
    method Bool notEmptyEnqView(UInt#(TLog#(num_fifos)) fifo_sel);
    method Bit#(num_fifos) notEmptyVector();
    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel);
    method Bool is_ready();
endinterface

// ============================================================================
// Implementation
// ============================================================================
module mkPagedRegFileOfFIFOs(PagedRegFileOfFIFOs#(num_fifos, total_pages, page_size, fifo_type))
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
    // Storage
    // ------------------------------------------------------------------
    RegFile#(SlotAddr#(total_pages, page_size), fifo_type) storage <- mkRegFileFull();
    RegFile#(PageID#(total_pages), PageID#(total_pages)) next_page <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Per-FIFO metadata
    // ------------------------------------------------------------------
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))      head_pages    <- mkRegFileFull();
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))      tail_pages    <- mkRegFileFull();
    RegFile#(FifoID#(num_fifos), PageOffset#(page_size))    read_offsets  <- mkRegFileFull();
    RegFile#(FifoID#(num_fifos), PageOffset#(page_size))    write_offsets <- mkRegFileFull();

    Reg#(Vector#(num_fifos, Bool)) head_valid <- mkReg(replicate(False));
    Reg#(Vector#(num_fifos, Bool)) not_empty  <- mkReg(replicate(False));

    // ------------------------------------------------------------------
    // Free-page stack
    // ------------------------------------------------------------------
    RegFile#(PageCount#(total_pages), PageID#(total_pages)) free_stack <- mkRegFileFull();
    Reg#(PageCount#(total_pages)) free_top <- mkReg(0);

    // ------------------------------------------------------------------
    // Lazy clear reclamation
    // ------------------------------------------------------------------
    Reg#(Vector#(num_fifos, Bool))                          clearing_active <- mkReg(replicate(False));
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))      clearing_head  <- mkRegFileFull();
    RegFile#(FifoID#(num_fifos), PageID#(total_pages))      clearing_tail  <- mkRegFileFull();

    // ------------------------------------------------------------------
    // Initialisation
    // ------------------------------------------------------------------
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(PageCount#(total_pages)) init_idx <- mkReg(0);

    rule do_init if (!initialized);
        PageID#(total_pages) page_id = truncate(init_idx);
        free_stack.upd(init_idx, page_id);
        if (init_idx + 1 == fromInteger(valueOf(total_pages))) begin
            free_top    <= fromInteger(valueOf(total_pages));
            initialized <= True;
        end
        init_idx <= init_idx + 1;
    endrule

    // ------------------------------------------------------------------
    // Background page reclamation for clear
    // ------------------------------------------------------------------
    for (Integer i = 0; i < valueOf(num_fifos); i = i + 1) begin
        rule reclaim_page if (initialized && clearing_active[i]);
            FifoID#(num_fifos) fid = fromInteger(i);
            let pg = clearing_head.sub(fid);
            let tl = clearing_tail.sub(fid);

            // Push this page back onto the free stack
            free_stack.upd(free_top, pg);
            free_top <= free_top + 1;

            let new_clearing_active = clearing_active;
            if (pg == tl) begin
                // Last page in chain – done
                new_clearing_active[i] = False;
            end else begin
                // Advance to next page in chain
                clearing_head.upd(fid, next_page.sub(pg));
            end
            clearing_active <= new_clearing_active;
        endrule
    end

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------
    function SlotAddr#(total_pages, page_size) computeSlotAddr(
            PageID#(total_pages) pg,
            PageOffset#(page_size) off);
        SlotAddr#(total_pages, page_size) base = extend(pg) * fromInteger(valueOf(page_size));
        return base + extend(off);
    endfunction

    function PageID#(total_pages) peekFreeStack();
        return free_stack.sub(free_top - 1);
    endfunction

    // ------------------------------------------------------------------
    // Methods
    // ------------------------------------------------------------------
    method Action enq(UInt#(TLog#(num_fifos)) fifo_sel, fifo_type token) if (initialized);
        let hv = head_valid[fifo_sel];
        let wr_off = write_offsets.sub(fifo_sel);

        if (!hv) begin
            // FIFO is empty – allocate a fresh page
            let new_page = peekFreeStack();
            free_top <= free_top - 1;

            head_pages.upd(fifo_sel, new_page);
            tail_pages.upd(fifo_sel, new_page);
            // No next_page write needed – single page tracked via head==tail

            storage.upd(computeSlotAddr(new_page, 0), token);
            write_offsets.upd(fifo_sel, 1);
            read_offsets.upd(fifo_sel, 0);

            let new_hv = head_valid;
            new_hv[fifo_sel] = True;
            head_valid <= new_hv;
            let new_ne = not_empty;
            new_ne[fifo_sel] = True;
            not_empty <= new_ne;
        end
        else if (wr_off < fromInteger(valueOf(page_size))) begin
            // Current tail page has room
            let tail_pg = tail_pages.sub(fifo_sel);
            storage.upd(computeSlotAddr(tail_pg, truncate(wr_off)), token);
            write_offsets.upd(fifo_sel, wr_off + 1);
            // Mark non-empty (needed when FIFO was drained to empty but page kept)
            let new_ne = not_empty;
            new_ne[fifo_sel] = True;
            not_empty <= new_ne;
        end
        else begin
            // Tail page full – allocate new page and chain
            let old_tail = tail_pages.sub(fifo_sel);
            let new_page = peekFreeStack();
            free_top <= free_top - 1;

            next_page.upd(old_tail, new_page);   // one write to next_page
            tail_pages.upd(fifo_sel, new_page);

            storage.upd(computeSlotAddr(new_page, 0), token);
            write_offsets.upd(fifo_sel, 1);
            // Mark non-empty
            let new_ne = not_empty;
            new_ne[fifo_sel] = True;
            not_empty <= new_ne;
        end
    endmethod

    method Action deq(UInt#(TLog#(num_fifos)) fifo_sel) if (initialized);
        let head_pg = head_pages.sub(fifo_sel);
        let tail_pg = tail_pages.sub(fifo_sel);
        let rd_off  = read_offsets.sub(fifo_sel);
        let wr_off  = write_offsets.sub(fifo_sel);

        PageOffset#(page_size) next_rd = rd_off + 1;
        Bool is_single_page = (head_pg == tail_pg);

        if (next_rd == fromInteger(valueOf(page_size))) begin
            // Consumed entire head page – free it and advance
            free_stack.upd(free_top, head_pg);
            free_top <= free_top + 1;
            read_offsets.upd(fifo_sel, 0);

            if (is_single_page) begin
                // Was the only page – FIFO is now empty
                let new_hv = head_valid;
                new_hv[fifo_sel] = False;
                head_valid <= new_hv;
                let new_ne = not_empty;
                new_ne[fifo_sel] = False;
                not_empty <= new_ne;
                write_offsets.upd(fifo_sel, 0);
            end else begin
                head_pages.upd(fifo_sel, next_page.sub(head_pg));
            end
        end
        else begin
            // Check if this deq empties a partially-filled single page
            Bool becomes_empty = is_single_page && (next_rd == wr_off);

            if (becomes_empty) begin
                // Reset offsets so next enq reuses the same page from slot 0
                read_offsets.upd(fifo_sel, 0);
                write_offsets.upd(fifo_sel, 0);
                let new_ne = not_empty;
                new_ne[fifo_sel] = False;
                not_empty <= new_ne;
            end else begin
                read_offsets.upd(fifo_sel, next_rd);
            end
        end
    endmethod

    method fifo_type first(UInt#(TLog#(num_fifos)) fifo_sel);
        let head_pg = head_pages.sub(fifo_sel);
        let rd_off  = read_offsets.sub(fifo_sel);
        return storage.sub(computeSlotAddr(head_pg, truncate(rd_off)));
    endmethod

    method Bool notEmpty(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[fifo_sel];
    endmethod

    method Bool notEmptyEnqView(UInt#(TLog#(num_fifos)) fifo_sel);
        return not_empty[fifo_sel];
    endmethod

    method Bit#(num_fifos) notEmptyVector();
        return pack(not_empty);
    endmethod

    method Bool notFull(UInt#(TLog#(num_fifos)) fifo_sel);
        if (!head_valid[fifo_sel]) begin
            return free_top > 0;
        end else begin
            let wr_off = write_offsets.sub(fifo_sel);
            if (wr_off < fromInteger(valueOf(page_size))) begin
                return True;
            end else begin
                return free_top > 0;
            end
        end
    endmethod

    method Action clear(UInt#(TLog#(num_fifos)) fifo_sel) if (initialized);
        if (head_valid[fifo_sel]) begin
            // Schedule lazy page reclamation – store both head and tail
            let new_ca = clearing_active;
            new_ca[fifo_sel] = True;
            clearing_active <= new_ca;
            clearing_head.upd(fifo_sel, head_pages.sub(fifo_sel));
            clearing_tail.upd(fifo_sel, tail_pages.sub(fifo_sel));
        end

        // Immediately reset FIFO metadata
        let new_hv = head_valid;
        new_hv[fifo_sel] = False;
        head_valid <= new_hv;
        let new_ne = not_empty;
        new_ne[fifo_sel] = False;
        not_empty <= new_ne;
        read_offsets.upd(fifo_sel, 0);
        write_offsets.upd(fifo_sel, 0);
    endmethod

    method Bool is_ready();
        return initialized;
    endmethod

endmodule

endpackage
