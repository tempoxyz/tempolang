// spf drivers/stub_input.tl: compile-time stand-in for src-tl/spf/input.tl until that lane lands it
// (docs/ARCHITECTURE.md, Zone SPF). NEVER in the core lists: tests/spf/files.sh --stubs appends it only while
// src-tl/spf/input.tl is not listed in src-tl/spf/build.d. Reaching a stub prints err Internal or
// MalformedInput. Owner: driver+assembly lane.

const SPI_B_NUMBER = 0;
const SPI_B_PARENT_HASH = 1;
const SPI_B_TIMESTAMP = 2;
const SPI_B_MILLIS = 3;
const SPI_B_BENEFICIARY = 4;
const SPI_B_KIND = 5;
const SPI_B_DEPOSITS = 6;
const SPI_B_DECRYPTIONS = 8;
const SPI_B_ENABLED_TOKENS = 10;
const SPI_B_NHEADERS = 12;
const SPI_B_HEADERS = 13;
const SPI_B_HAS_FINALIZE = 14;
const SPI_B_FINALIZE_COUNT = 15;
const SPI_B_NSENDERS = 16;
const SPI_B_SENDERS = 17;
const SPI_B_NTXS = 18;
const SPI_B_TXS = 19;
var spi_cfg: u64;
var spi_cfg_len: u64;
var spi_parent_chain_id: u64;
var spi_zone_id: u64;
var spi_tempo_block_number: u64;
var spi_anchor_block_number: u64;
var spi_anchor_hash: u64;
var spi_expected_wbi: u64;
var spi_parent_rec: u64;
var spi_nblocks: u64;
var spi_zone_nnodes: u64;
var spi_zone_nodes: u64;
var spi_zone_ncodes: u64;
var spi_zone_codes: u64;
var spi_tempo_hdr: u64;
var spi_tempo_hdr_len: u64;
var spi_tempo_nnodes: u64;
var spi_tempo_nodes: u64;
var spi_nancestry: u64;
var spi_ancestry: u64;
fn spi_parse(a: u64, n: u64) -> u64 {
    return 1 + (a & 0) + (n & 0);
}
fn spi_blk(i: u64) -> u64 {
    return i & 0;
}
@legacy;
