//! LAPACK over rstd's BLAS: OpenBLAS's own routines where it has them,
//! ReLAPACK's, faer's methods and Reference-LAPACK's past those, behind
//! Reference-LAPACK's interfaces in the BLAS's conventions
//! (`../blas/readme.md`). `getrf` is ReLAPACK's by default; `-Drelapack`
//! takes its `potrf`, `trtri` and `lauum` too (`algorithms.zig`).

const options = @import("lapack_options");
const algorithms = @import("algorithms.zig");
const types = rstd.math.kernels.blas.types;
const ops = @import("ops.zig");
const auxiliary = @import("auxiliary.zig");
const cholesky = @import("cholesky.zig");
const lu = @import("lu.zig");
const getrf_complete = @import("getrf_complete.zig");
const gbtrf_factor = @import("gbtrf.zig");
const triangular = @import("triangular.zig");
const relapack = @import("relapack.zig");
const indefinite = @import("indefinite.zig");
const sytrf_factor = @import("sytrf.zig");
const sytrs_solve = @import("sytrs.zig");
const sytri_invert = @import("sytri.zig");
const lss = @import("lss.zig");
const sygv_solve = @import("sygv.zig");
const gghrd_reduce = @import("gghrd.zig");
const qz_complex = @import("qz_complex.zig");
const qz_real = @import("qz_real.zig");
const ggev_complex = @import("ggev_complex.zig");
const ggev_real = @import("ggev_real.zig");
const gges_schur = @import("gges.zig");
const tgexc_move = @import("tgexc.zig");
const tgsen_reorder = @import("tgsen.zig");
const householder = @import("householder.zig");
const qr = @import("qr.zig");
const qr_solve = @import("qr_solve.zig");
const lq = @import("lq.zig");
const rq = @import("rq.zig");
const gqr = @import("gqr.zig");
const gls = @import("gls.zig");
const qr_pivot = @import("qr_pivot.zig");
const lsq = @import("lsq.zig");
const tridiag = @import("tridiag.zig");
const tridiag_evd = @import("tridiag_evd.zig");
const evd = @import("evd.zig");
const sytrd_reduce = @import("sytrd.zig");
const pstrf_factor = @import("pstrf.zig");
const drivers = @import("drivers.zig");
const norm_structured = @import("norm_structured.zig");
const condition_estimates = @import("condition_estimates.zig");
const gbtrs_solve = @import("gbtrs.zig");
const pbtrs_solve = @import("pbtrs.zig");
const packed_cholesky = @import("pptrf.zig");
const balance = @import("balance.zig");
const hessenberg = @import("hessenberg.zig");
const real_schur = @import("real_schur.zig");
const complex_schur = @import("complex_schur.zig");
const schur = @import("schur.zig");
const trsna_condition = @import("trsna.zig");
const geevx_driver = @import("geevx.zig");
const gsvd = @import("ggsvd3.zig");
const trevc_vectors = @import("trevc.zig");
const sylvester = @import("sylvester.zig");
const trsyl_solve = @import("trsyl.zig");
const tgsyl_solve = @import("tgsyl.zig");
const bidiag = @import("bidiag.zig");
const bidiag_svd = @import("bidiag_svd.zig");
const svd = @import("svd.zig");
const svd_selected = @import("gesvdx.zig");
const one_sided = @import("gesvj.zig");
const preconditioned = @import("gejsv.zig");
const norm = @import("norm.zig");
const equilibrate = @import("equilibrate.zig");
const refine = @import("gerfs.zig");
const expert = @import("gesvx.zig");
const bisect = @import("stebz.zig");
const inverse_iteration = @import("stein.zig");
const tridiagonal_q = @import("ormtr.zig");
const selected = @import("syevx.zig");
const mrrr = @import("stemr.zig");
const relatively_robust = @import("syevr.zig");

pub const Uplo = types.Uplo;
pub const Trans = types.Trans;
pub const Diag = types.Diag;
pub const Side = types.Side;

// Each `...Error` is its routine's bad arguments by plain names (issues
// #313 to #319), `error.OutOfMemory` and `error.Canceled` where it can
// meet them, and the failures its doc names.
/// `potrf`: `error.NotPositiveDefinite`.
pub const PotrfError = cholesky.PotrfError;
/// `potf2`: `error.NotPositiveDefinite`; it allocates nothing.
pub const Potf2Error = cholesky.Potf2Error;
pub const PotrsError = cholesky.PotrsError;
/// `potri`: `error.Singular`.
pub const PotriError = cholesky.PotriError;
/// `pbtrf`: `error.NotPositiveDefinite`.
pub const PbtrfError = relapack.PbtrfError;
/// Whether `potrf`, `trtri` and `lauum` are ReLAPACK's too (`-Drelapack`);
/// `getrf` is either way (issue #1297).
pub const uses_relapack = options.relapack;
pub const potrf = if (algorithms.potrf == .relapack) relapack.potrf else cholesky.potrf;
/// `posv`: `potrf`'s errors, `B` untouched when `A` is not positive definite.
pub const PosvError = drivers.PosvError;
pub const posv = drivers.posv;
pub const potf2 = cholesky.potf2;
pub const potrs = cholesky.potrs;
pub const potri = cholesky.potri;
pub const pbtrf = relapack.pbtrf;
/// `pbtrs`: a bad `uplo` or shape.
pub const PbtrsError = pbtrs_solve.PbtrsError;
pub const pbtrs = pbtrs_solve.pbtrs;
/// `pptrf`: `error.NotPositiveDefinite`.
pub const PptrfError = packed_cholesky.PptrfError;
/// `pptrs`: a bad `uplo` or shape.
pub const PptrsError = packed_cholesky.PptrsError;
pub const pptrf = packed_cholesky.pptrf;
pub const pptrs = packed_cholesky.pptrs;

/// `getrf`: returns the first zero `U(i, i)`'s `i` (0-based), or null.
pub const GetrfError = lu.GetrfError;
/// `getrs`: a pivot outside `0..n - 1` (0-based) is `error.PivotOutOfRange`.
pub const GetrsError = lu.GetrsError;
/// `gesv`: `error.Singular`.
pub const GesvError = lu.GesvError;
/// `getri`: `error.Singular`.
pub const GetriError = lu.GetriError;
/// `gbtrf`: returns the first zero `U(i, i)`'s `i` (0-based), or null.
pub const GbtrfError = gbtrf_factor.GbtrfError;
pub const getrf = lu.getrf;
pub const getrs = lu.getrs;
pub const gesv = lu.gesv;
pub const getri = lu.getri;
pub const gbtrf = gbtrf_factor.gbtrf;
/// `gbtrs`: a bad `trans`, pivot or shape, before `B` is touched.
pub const GbtrsError = gbtrs_solve.GbtrsError;
pub const gbtrs = gbtrs_solve.gbtrs;
/// `gbsv`: `Singular` for a zero `U(i, i)`, `B` untouched.
pub const GbsvError = drivers.GbsvError;
pub const gbsv = drivers.gbsv;
/// `getrfComplete`: `P A Q = L U` with complete pivoting (faer's); returns
/// the rank.
pub const GetrfCompleteError = getrf_complete.GetrfCompleteError;
/// `getrsComplete`: a bad `trans`, pivot or shape, before `B` is touched.
pub const GetrsCompleteError = getrf_complete.GetrsCompleteError;
pub const getrfComplete = getrf_complete.getrfComplete;
pub const getrsComplete = getrf_complete.getrsComplete;

/// `trtri`: `error.Singular`.
pub const TrtriError = triangular.TrtriError;
/// `trti2`, `lauum`, `lauu2`.
pub const LauumError = triangular.LauumError;
/// `trtrs`: `error.Singular`.
pub const TrtrsError = triangular.TrtrsError;
pub const trtri = if (algorithms.trtri == .relapack) relapack.trtri else triangular.trtri;
pub const trti2 = triangular.trti2;
pub const lauum = if (algorithms.lauum == .relapack) relapack.lauum else triangular.lauum;
pub const lauu2 = triangular.lauu2;
pub const trtrs = triangular.trtrs;

/// `sytrf`, `hetrf`, `sytrfRook`, `hetrfRook`: they return the first row of
/// the first zero block of `D` (0-based), or null.
pub const SytrfError = sytrf_factor.SytrfError;
/// One entry of `sytrf`'s pivots: a row (0-based) and its block of `D`.
pub const Pivot = sytrf_factor.Pivot;
/// `sygst`'s and `hegst`'s eigenproblem, LAPACK's `itype`.
pub const GeneralizedProblem = relapack.GeneralizedProblem;
/// `sygst`, `hegst`.
pub const SygstError = relapack.SygstError;
pub const sytrf = sytrf_factor.sytrf;
pub const hetrf = sytrf_factor.hetrf;
pub const sytrfRook = sytrf_factor.sytrfRook;
pub const hetrfRook = sytrf_factor.hetrfRook;
/// `sytrs`, `hetrs`, `sytrsRook`, `hetrsRook`: a bad pivot or shape, before
/// `B` is touched.
pub const SytrsError = sytrs_solve.SytrsError;
pub const sytrs = sytrs_solve.sytrs;
pub const hetrs = sytrs_solve.hetrs;
/// `sytri`, `hetri`: `error.Singular` for a zero 1 x 1 block, `A` untouched.
pub const SytriError = sytri_invert.SytriError;
pub const sytri = sytri_invert.sytri;
pub const hetri = sytri_invert.hetri;
pub const sytrsRook = sytrs_solve.sytrsRook;
pub const hetrsRook = sytrs_solve.hetrsRook;
/// `sysv`, `hesv`: `Singular` for a zero block of `D`, `B` untouched.
pub const SysvError = drivers.SysvError;
pub const sysv = drivers.sysv;
pub const hesv = drivers.hesv;
pub const sygst = relapack.sygst;
pub const hegst = relapack.hegst;

pub const GeqrfError = qr.GeqrfError;
/// `orgqr`, `ungqr`.
pub const OrgqrError = qr.OrgqrError;
/// `ormqr`, `unmqr`.
pub const OrmqrError = qr.OrmqrError;
/// `gels`: `error.Singular` when rank deficient.
pub const GelsError = qr_solve.GelsError;
pub const GelqfError = lq.GelqfError;
pub const OrglqError = lq.OrglqError;
pub const OrmlqError = lq.OrmlqError;
pub const GerqfError = rq.GerqfError;
pub const OrgrqError = rq.OrgrqError;
pub const OrmrqError = rq.OrmrqError;
pub const GgqrfError = gqr.GgqrfError;
pub const GgrqfError = gqr.GgrqfError;
/// `gglse`, `ggglm`: an error per rank deficiency (the reference's `INFO` 1 and 2).
pub const GglseError = gls.GglseError;
pub const GgglmError = gls.GgglmError;
pub const Geqp3Error = qr_pivot.Geqp3Error;
pub const GelsyError = lsq.GelsyError;
/// `gelss`, `gelsd`: `error.NoConvergence` from the SVD.
pub const GelssError = lss.GelssError;
pub const GelsdError = lss.GelsdError;
pub const geqrf = qr.geqrf;
pub const orgqr = qr.orgqr;
pub const ungqr = qr.orgqr;
pub const ormqr = qr.ormqr;
pub const unmqr = qr.ormqr;
pub const gels = qr_solve.gels;
pub const gelqf = lq.gelqf;
pub const orglq = lq.orglq;
pub const unglq = lq.orglq;
pub const ormlq = lq.ormlq;
pub const unmlq = lq.ormlq;
pub const gerqf = rq.gerqf;
pub const orgrq = rq.orgrq;
pub const ungrq = rq.orgrq;
pub const ormrq = rq.ormrq;
pub const unmrq = rq.ormrq;
pub const ggqrf = gqr.ggqrf;
pub const ggrqf = gqr.ggrqf;
pub const gglse = gls.gglse;
pub const ggglm = gls.ggglm;
pub const geqp3 = qr_pivot.geqp3;
pub const gelsy = lsq.gelsy;
pub const gelss = lss.gelss;
pub const gelsd = lss.gelsd;

/// `syevd`, `heevd`, `syev`, `heev`: `error.NoConvergence`, also for a NaN or
/// infinity in `A`.
pub const SyevError = evd.SyevError;
/// The eigensolvers' `jobz`, `jobvl`, `jobvr`.
pub const VectorJob = evd.VectorJob;
pub const syevd = evd.syevd;
/// `sytrd` (`hetrd`): the reduction to real tridiagonal form `syevd` runs.
pub const SytrdError = sytrd_reduce.SytrdError;
pub const sytrd = sytrd_reduce.sytrd;
/// `pstrf`: the Cholesky factor with complete pivoting; returns the rank.
pub const PstrfError = pstrf_factor.PstrfError;
pub const pstrf = pstrf_factor.pstrf;
pub const hetrd = sytrd_reduce.sytrd;
pub const heevd = evd.syevd;
pub const syev = evd.syev;
pub const heev = evd.syev;
/// `sygv`, `sygvd`, `hegv`, `hegvd`: a bad shape, `B` not positive
/// definite, or no convergence.
pub const SygvError = sygv_solve.SygvError;
pub const sygv = sygv_solve.sygv;
pub const sygvd = sygv_solve.sygvd;
pub const hegv = sygv_solve.hegv;
pub const hegvd = sygv_solve.hegvd;
pub const GghrdError = gghrd_reduce.GghrdError;
pub const gghrd = gghrd_reduce.gghrd;
pub const HgeqzError = qz_complex.HgeqzError;
pub const hgeqzComplex = qz_complex.hgeqzComplex;
pub const hgeqzReal = qz_real.hgeqzReal;
/// `ggevComplex`, `ggevReal`, `ggesComplex`, `ggesReal`: bad shapes, a NaN or
/// infinity, or no convergence.
pub const GgevError = ggev_complex.GgevError;
pub const ggevComplex = ggev_complex.ggevComplex;
pub const ggevReal = ggev_real.ggevReal;
pub const ggesComplex = gges_schur.ggesComplex;
pub const ggesReal = gges_schur.ggesReal;
/// `gges`: returns `sdim`; `error.SelectChanged`, `error.SwapRejected`.
pub const GgesError = gges_schur.GgesError;
pub const PairSelector = gges_schur.PairSelector;
pub const gges = gges_schur.gges;
/// `tgexc`: `ifst` and `ilst` 0-based; `error.SwapRejected`: a swap too
/// ill-conditioned to make.
pub const TgexcError = tgexc_move.TgexcError;
pub const tgexc = tgexc_move.tgexc;
/// `tgsen`: returns `ReorderedPencil`; `error.SwapRejected`.
pub const TgsenError = tgsen_reorder.TgsenError;
/// `tgsen`'s `IJOB`.
pub const TgsenJob = tgsen_reorder.TgsenJob;
/// `tgsen`'s result: the cluster's size, its projections and separations as `job` asks.
pub const ReorderedPencil = tgsen_reorder.ReorderedPencil;
pub const tgsen = tgsen_reorder.tgsen;

/// `geev`: a NaN in `A` is `error.NanInA`; `error.NoConvergence` (also for
/// an infinity in `A`), the count of eigenvalues not found in the last
/// argument.
pub const GeevError = evd.GeevError;
/// `geevx`: `geev`'s errors and `error.MissingVectors`; returns `gebal`'s block
/// and `ABNRM`.
pub const GeevxError = geevx_driver.GeevxError;
pub const BalancedEigenproblem = geevx_driver.Balanced;
pub const geevx = geevx_driver.geevx;
/// `ggsvd3`: returns `k` and `l`; `error.NoConvergence`.
pub const Ggsvd3Error = gsvd.Ggsvd3Error;
pub const GsvdRanks = gsvd.Ranks;
pub const ggsvd3 = gsvd.ggsvd3;
/// `geev`'s eigenvalues: `.{ .re = wr, .im = wi }` real, `w` complex.
pub const Eigenvalues = schur.Eigenvalues;
/// `hseqr`: its block `lo..hi` 0-based, `hi` past the end, as `gebal`
/// returns it; `error.NoConvergence`.
pub const HseqrError = schur.HseqrError;
pub const SchurJob = schur.SchurJob;
pub const SchurVectors = schur.SchurVectors;
/// `gees`: returns `sdim`; a NaN in `A` is `error.NanInA`;
/// `error.NoConvergence`, `error.SelectChanged`, `error.SwapRejected`.
pub const GeesError = schur.GeesError;
pub const EigenvalueSelector = schur.EigenvalueSelector;
/// `trevc3`: returns the columns used (the reference's `m`).
pub const Trevc3Error = trevc_vectors.Trevc3Error;
pub const EigenvectorSide = trevc_vectors.EigenvectorSide;
pub const EigenvectorSelection = trevc_vectors.EigenvectorSelection;
/// `gebal`'s and `gebak`'s `JOB`.
pub const Balancing = balance.Balancing;
/// `gebal`'s result: the block `lo..hi` (0-based, `hi` past the end)
/// outside which `A` is triangular.
pub const BalancedRange = balance.BalancedRange;
/// `gebal`: returns its block; a NaN in `A` is `error.NanInA`. `scale`'s
/// swapped rows are 0-based.
pub const GebalError = balance.GebalError;
/// `gebak`: a swapped row in `scale` past `V`'s is `error.PivotOutOfRange`.
pub const GebakError = balance.GebakError;
/// `gehrd`, `orghr`.
pub const GehrdError = hessenberg.GehrdError;
pub const OrghrError = hessenberg.OrghrError;
/// `trexc`'s and `trsen`'s `COMPQ`.
pub const ReorderVectors = schur.ReorderVectors;
/// `trsen`'s `JOB`.
pub const ConditionJob = schur.ConditionJob;
/// `trexc`: `ifst` and `ilst` 0-based; `error.SwapRejected`, real only: a
/// swap too ill-conditioned to make.
pub const TrexcError = schur.TrexcError;
/// `trsen`: returns `ReorderedSchur`; `error.SwapRejected`.
pub const TrsenError = schur.TrsenError;
/// `trsen`'s result: the cluster's size, and its condition numbers as `job` asks.
pub const ReorderedSchur = schur.ReorderedSchur;
/// `trsyl`: returns `SylvesterSolution`, `scale` and `perturbed` for close eigenvalues.
pub const TrsylError = trsyl_solve.TrsylError;
/// `trsyl`'s result.
pub const SylvesterSolution = trsyl_solve.SylvesterSolution;
/// `tgsyl`: returns `GeneralizedSylvesterSolution`, `scale`, `separation` as `ijob` asks and
/// `perturbed` for close eigenvalues.
pub const TgsylError = tgsyl_solve.TgsylError;
/// `tgsyl`'s result.
pub const GeneralizedSylvesterSolution = tgsyl_solve.GeneralizedSylvesterSolution;
pub const geev = evd.geev;
pub const hseqr = schur.hseqr;
pub const gees = schur.gees;
pub const trevc3 = trevc_vectors.trevc3;
pub const trevc = trevc_vectors.trevc3;
pub const gebal = balance.gebal;
pub const gebak = balance.gebak;
pub const gehrd = hessenberg.gehrd;
pub const orghr = hessenberg.orghr;
pub const unghr = hessenberg.orghr;
pub const trexc = schur.trexc;
pub const trsen = schur.trsen;
/// `trsna`: returns the count, the reference's `M`.
pub const TrsnaError = trsna_condition.TrsnaError;
pub const TrsnaJob = trsna_condition.TrsnaJob;
pub const trsna = trsna_condition.trsna;
pub const trsyl = trsyl_solve.trsyl;
pub const tgsyl = tgsyl_solve.tgsyl;

/// `gesvd`: both jobs `.overwrite` is `error.ConflictingJobs`; `error.NoConvergence`,
/// its count of unconverged superdiagonals in the last argument.
pub const GesvdError = svd.GesvdError;
/// `gesdd`: a NaN in `A` is `error.NanInA`; `error.NoConvergence`.
pub const GesddError = svd.GesddError;
/// `gesvd`'s and `gesdd`'s jobs.
pub const SingularVectorJob = svd.SingularVectorJob;
pub const gesvd = svd.gesvd;
pub const gesdd = svd.gesdd;
/// `gesvdx`: returns the count found; `error.NanInA`, `error.NoConvergence`.
pub const GesvdxError = svd_selected.GesvdxError;
pub const gesvdx = svd_selected.gesvdx;
/// `gesvj`: the SVD by one-sided Jacobi, real and complex.
pub const MatrixShape = one_sided.MatrixShape;
pub const LeftJob = one_sided.LeftJob;
pub const RotationJob = one_sided.RotationJob;
pub const Jacobi = one_sided.Jacobi;
pub const GesvjError = one_sided.GesvjError;
pub const gesvj = one_sided.gesvj;
/// `gejsv`: the preconditioned Jacobi SVD, real and complex.
pub const Accuracy = preconditioned.Accuracy;
pub const LeftVectors = preconditioned.LeftVectors;
pub const RightVectors = preconditioned.RightVectors;
pub const JacobiOptions = preconditioned.Options;
pub const Preconditioned = preconditioned.Preconditioned;
pub const GejsvError = preconditioned.GejsvError;
pub const gejsv = preconditioned.gejsv;

/// `lange`'s and `gecon`'s `NORM`.
pub const NormType = norm.NormType;
/// `lange`: a slice too short or short `lda`, or `error.OutOfMemory`.
pub const LangeError = norm.LangeError;
/// `gecon`: returns `rcond`; a negative, NaN or infinite `anorm` is
/// `error.NormOutOfRange`; `error.EstimateFailed`.
pub const GeconError = norm.GeconError;
pub const LasetError = auxiliary.LasetError;
pub const lange = norm.lange;
/// `lansy`, `lanhe`, `lantr`: `lange` for one triangle or a trapezoid.
pub const LansyError = norm_structured.LansyError;
pub const LantrError = norm_structured.LantrError;
pub const lansy = norm_structured.lansy;
pub const lanhe = norm_structured.lanhe;
pub const lantr = norm_structured.lantr;
/// `trcon`, `pocon`: reciprocal condition estimates, as `gecon`'s.
pub const TrconError = condition_estimates.TrconError;
pub const PoconError = condition_estimates.PoconError;
pub const trcon = condition_estimates.trcon;
pub const pocon = condition_estimates.pocon;
pub const gecon = norm.gecon;
/// `geequ`, `laqge`: row and column equilibration; `geequ` reports a zero
/// row or column as an error, `laqge` returns what it scaled.
pub const Equilibration = equilibrate.Equilibration;
pub const EquilibrationScaling = equilibrate.Scaling;
pub const GeequError = equilibrate.GeequError;
pub const LaqgeError = equilibrate.LaqgeError;
pub const geequ = equilibrate.geequ;
pub const laqge = equilibrate.laqge;
/// `gerfs`: a `trans` it does not take, a bad pivot or shape.
pub const GerfsError = refine.GerfsError;
pub const gerfs = refine.gerfs;
/// `gesvx`: `gesv` with equilibration, refinement and error bounds; a
/// singular `U` or an ill-conditioned `A` is in its report, not an error.
pub const FactorizationInput = expert.FactorizationInput;
pub const LuSolveReport = expert.LuSolveReport;
pub const GesvxError = expert.GesvxError;
pub const gesvx = expert.gesvx;
/// `stebz`: selected eigenvalues of a symmetric tridiagonal by bisection.
pub const SpectrumRange = bisect.SpectrumRange;
pub const SpectrumOrder = bisect.SpectrumOrder;
pub const BisectedEigenvalues = bisect.BisectedEigenvalues;
pub const StebzError = bisect.StebzError;
pub const stebz = bisect.stebz;
/// `stein`: eigenvectors of a symmetric tridiagonal by inverse iteration.
pub const SteinError = inverse_iteration.SteinError;
pub const stein = inverse_iteration.stein;
/// `ormtr`, `unmtr`: multiplying by `sytrd`'s `Q`.
pub const OrmtrError = tridiagonal_q.OrmtrError;
pub const ormtr = tridiagonal_q.ormtr;
pub const unmtr = tridiagonal_q.ormtr;
/// `syevx`, `heevx`: selected eigenvalues and vectors by bisection and inverse iteration.
pub const SelectedEigenpairs = selected.SelectedEigenpairs;
pub const SyevxError = selected.SyevxError;
pub const syevx = selected.syevx;
pub const heevx = selected.syevx;
/// `stemr`: selected eigenvalues and vectors of a symmetric tridiagonal by MRRR.
pub const MrrrEigenpairs = mrrr.MrrrEigenpairs;
pub const StemrError = mrrr.StemrError;
pub const stemr = mrrr.stemr;
/// `syevr`, `heevr`: selected eigenvalues and vectors, MRRR for all of them.
pub const SyevrError = relatively_robust.SyevrError;
pub const syevr = relatively_robust.syevr;
pub const heevr = relatively_robust.syevr;
pub const laset = auxiliary.laset;
pub const lapy2 = auxiliary.lapy2;
// ---- scratch from a caller-owned `ScratchCache` (issue #1482) ----------------------

/// The cache the `*With` forms take (`blas.ScratchCache`).
pub const ScratchCache = rstd.math.kernels.blas.ScratchCache;
pub const potrfWith = if (algorithms.potrf == .relapack) relapack.potrfWith else cholesky.potrfWith;
pub const posvWith = drivers.posvWith;
pub const potrsWith = cholesky.potrsWith;
pub const potriWith = cholesky.potriWith;
pub const pbtrsWith = pbtrs_solve.pbtrsWith;
pub const pptrfWith = packed_cholesky.pptrfWith;
pub const pptrsWith = packed_cholesky.pptrsWith;
pub const getrfWith = lu.getrfWith;
pub const getrsWith = lu.getrsWith;
pub const gesvWith = lu.gesvWith;
pub const getriWith = lu.getriWith;
pub const gbtrsWith = gbtrs_solve.gbtrsWith;
pub const gbsvWith = drivers.gbsvWith;
pub const getrsCompleteWith = getrf_complete.getrsCompleteWith;
pub const trtriWith = if (algorithms.trtri == .relapack) relapack.trtriWith else triangular.trtriWith;
pub const lauumWith = if (algorithms.lauum == .relapack) relapack.lauumWith else triangular.lauumWith;
pub const trtrsWith = triangular.trtrsWith;
pub const sytrfWith = sytrf_factor.sytrfWith;
pub const hetrfWith = sytrf_factor.hetrfWith;
pub const sytrfRookWith = sytrf_factor.sytrfRookWith;
pub const hetrfRookWith = sytrf_factor.hetrfRookWith;
pub const sytriWith = sytri_invert.sytriWith;
pub const hetriWith = sytri_invert.hetriWith;
pub const sysvWith = drivers.sysvWith;
pub const hesvWith = drivers.hesvWith;
pub const geqrfWith = qr.geqrfWith;
pub const orgqrWith = qr.orgqrWith;
pub const ungqrWith = qr.orgqrWith;
pub const ormqrWith = qr.ormqrWith;
pub const unmqrWith = qr.ormqrWith;
pub const gelsWith = qr_solve.gelsWith;
pub const gelqfWith = lq.gelqfWith;
pub const orglqWith = lq.orglqWith;
pub const unglqWith = lq.orglqWith;
pub const ormlqWith = lq.ormlqWith;
pub const unmlqWith = lq.ormlqWith;
pub const gerqfWith = rq.gerqfWith;
pub const orgrqWith = rq.orgrqWith;
pub const ungrqWith = rq.orgrqWith;
pub const ormrqWith = rq.ormrqWith;
pub const unmrqWith = rq.ormrqWith;
pub const ggqrfWith = gqr.ggqrfWith;
pub const ggrqfWith = gqr.ggrqfWith;
pub const gglseWith = gls.gglseWith;
pub const ggglmWith = gls.ggglmWith;
pub const geqp3With = qr_pivot.geqp3With;
pub const gelsyWith = lsq.gelsyWith;
pub const gelssWith = lss.gelssWith;
pub const gelsdWith = lss.gelsdWith;
pub const syevdWith = evd.syevdWith;
pub const sytrdWith = sytrd_reduce.sytrdWith;
pub const pstrfWith = pstrf_factor.pstrfWith;
pub const hetrdWith = sytrd_reduce.sytrdWith;
pub const heevdWith = evd.syevdWith;
pub const syevWith = evd.syevWith;
pub const heevWith = evd.syevWith;
pub const sygvWith = sygv_solve.sygvWith;
pub const sygvdWith = sygv_solve.sygvdWith;
pub const hegvWith = sygv_solve.hegvWith;
pub const hegvdWith = sygv_solve.hegvdWith;
pub const ggevComplexWith = ggev_complex.ggevComplexWith;
pub const ggevRealWith = ggev_real.ggevRealWith;
pub const ggesComplexWith = gges_schur.ggesComplexWith;
pub const ggesRealWith = gges_schur.ggesRealWith;
pub const ggesWith = gges_schur.ggesWith;
pub const tgexcWith = tgexc_move.tgexcWith;
pub const tgsenWith = tgsen_reorder.tgsenWith;
pub const geevxWith = geevx_driver.geevxWith;
pub const ggsvd3With = gsvd.ggsvd3With;
pub const geevWith = evd.geevWith;
pub const geesWith = schur.geesWith;
pub const trevc3With = trevc_vectors.trevc3With;
pub const trevcWith = trevc_vectors.trevc3With;
pub const gehrdWith = hessenberg.gehrdWith;
pub const orghrWith = hessenberg.orghrWith;
pub const unghrWith = hessenberg.orghrWith;
pub const trsnaWith = trsna_condition.trsnaWith;
pub const trsylWith = trsyl_solve.trsylWith;
pub const tgsylWith = tgsyl_solve.tgsylWith;
pub const gesvdWith = svd.gesvdWith;
pub const gesddWith = svd.gesddWith;
pub const gesvdxWith = svd_selected.gesvdxWith;
pub const gesvjWith = one_sided.gesvjWith;
pub const gejsvWith = preconditioned.gejsvWith;
pub const langeWith = norm.langeWith;
pub const lansyWith = norm_structured.lansyWith;
pub const lanheWith = norm_structured.lanheWith;
pub const lantrWith = norm_structured.lantrWith;
pub const trconWith = condition_estimates.trconWith;
pub const poconWith = condition_estimates.poconWith;
pub const gerfsWith = refine.gerfsWith;
pub const gesvxWith = expert.gesvxWith;
pub const steinWith = inverse_iteration.steinWith;
pub const ormtrWith = tridiagonal_q.ormtrWith;
pub const unmtrWith = tridiagonal_q.ormtrWith;
pub const syevxWith = selected.syevxWith;
pub const heevxWith = selected.syevxWith;
pub const syevrWith = relatively_robust.syevrWith;
pub const heevrWith = relatively_robust.syevrWith;

test {
    _ = cholesky;
    _ = lu;
    _ = gbtrf_factor;
    _ = triangular;
    _ = ops;
    _ = householder;
    _ = qr;
    _ = qr_solve;
    _ = tridiag;
    _ = tridiag_evd;
    _ = evd;
    _ = hessenberg;
    _ = real_schur;
    _ = complex_schur;
    _ = balance;
    _ = trevc_vectors;
    _ = bidiag;
    _ = bidiag_svd;
    _ = svd;
    _ = svd_selected;
    _ = @import("_test/gesvdx.zig");
    _ = relapack;
    _ = norm;
    _ = schur;
    _ = lq;
    _ = qr_pivot;
    _ = lsq;
    _ = sylvester;
    _ = trsyl_solve;
    _ = tgsyl_solve;
    _ = indefinite;
    _ = sytrf_factor;
    _ = sytrs_solve;
    _ = sygv_solve;
    _ = gghrd_reduce;
    _ = @import("_test/gghrd_blocked.zig");
    _ = qz_complex;
    _ = qz_real;
    _ = @import("_test/qz_real.zig");
    _ = @import("_test/givens.zig");
    _ = @import("_test/schur_sweep.zig");
    _ = @import("_test/schur_deflate.zig");
    _ = @import("_test/schur_multishift.zig");
    _ = @import("_test/qz_complex_sweep.zig");
    _ = @import("_test/qz_complex_deflate.zig");
    _ = @import("_test/qz_complex_blocked.zig");
    _ = @import("_test/qz_real_sweep.zig");
    _ = @import("_test/qz_real_deflate.zig");
    _ = @import("_test/qz_real_blocked.zig");
    _ = @import("_test/scratch_arena.zig");
    _ = @import("_test/cached.zig");
    _ = ggev_complex;
    _ = @import("_test/ggev_complex.zig");
    _ = ggev_real;
    _ = @import("_test/ggev_real.zig");
    _ = gges_schur;
    _ = @import("_test/gges.zig");
    _ = @import("_test/tgexc.zig");
    _ = @import("_test/lasq.zig");
    _ = @import("_test/pstrf.zig");
    _ = drivers;
    _ = @import("_test/norm_structured.zig");
    _ = @import("_test/condition_estimates.zig");
    _ = @import("_test/gbtrs.zig");
    _ = @import("_test/getrf_complete.zig");
    _ = @import("_test/pptrf.zig");
    _ = @import("_test/sytri.zig");
    _ = @import("_test/rq.zig");
    _ = @import("_test/gqr.zig");
    _ = @import("_test/gls.zig");
    _ = @import("_test/equilibrate.zig");
    _ = @import("_test/gerfs.zig");
    _ = @import("_test/gesvx.zig");
    _ = @import("_test/stebz.zig");
    _ = @import("_test/stein.zig");
    _ = @import("_test/mrrr_helpers.zig");
    _ = @import("_test/larrd.zig");
    _ = @import("_test/larrb.zig");
    _ = @import("_test/larre.zig");
    _ = @import("_test/lar1v.zig");
    _ = @import("_test/larrv.zig");
    _ = @import("_test/stemr.zig");
    _ = @import("_test/syevr.zig");
    _ = @import("_test/gsvj.zig");
    _ = @import("_test/gesvj.zig");
    _ = @import("_test/gejsv.zig");
    _ = @import("_test/bdsvdx.zig");
    _ = @import("_test/laqtr.zig");
    _ = trsna_condition;
    _ = @import("_test/trsna.zig");
    _ = geevx_driver;
    _ = @import("_test/geevx.zig");
    _ = @import("_test/tgsja.zig");
    _ = @import("_test/ggsvp3.zig");
    _ = gsvd;
    _ = @import("_test/ggsvd3.zig");
    _ = @import("_test/ormtr.zig");
    _ = @import("_test/syevx.zig");
    _ = pbtrs_solve;
    _ = @import("tgsen_condition.zig");
    _ = relapack_tests;
    _ = evd_tests;
    _ = norm_tests;
    _ = trexc_tests;
    _ = bidiag_svd_tests;
    _ = @import("_test/bidiag_halves.zig");
    _ = lu_tests;
    _ = lu_solve_tests;
    _ = svd_tests;
    _ = balance_tests;
    _ = cholesky_tests;
    _ = trevc_tests;
    _ = triangular_tests;
    _ = tgsyl_tests;
    _ = geev_tests;
    _ = hseqr_tests;
    _ = stebr_tests;
    _ = sytrd_tests;
    _ = lsq_tests;
    _ = qr_tests;
    _ = tridiag_evd_tests;
}

const std = @import("std");
const rstd = @import("rstd");
const testing = std.testing;
const check = @import("../blas/_test/check.zig");
const relapack_tests = @import("_test/relapack/__root__.zig");
const evd_tests = @import("_test/evd.zig");
const norm_tests = @import("_test/norm.zig");
const trexc_tests = @import("_test/trexc.zig");
const bidiag_svd_tests = @import("_test/bidiag_svd.zig");
const lu_tests = @import("_test/lu.zig");
const lu_solve_tests = @import("_test/lu_solve.zig");
const svd_tests = @import("_test/svd.zig");
const balance_tests = @import("_test/balance.zig");
const cholesky_tests = @import("_test/cholesky/__root__.zig");
const trevc_tests = @import("_test/trevc.zig");
const triangular_tests = @import("_test/triangular.zig");
const tgsyl_tests = @import("_test/tgsyl.zig");
const geev_tests = @import("_test/geev.zig");
const hseqr_tests = @import("_test/hseqr.zig");
const stebr_tests = @import("_test/stebr.zig");
const sytrd_tests = @import("_test/sytrd.zig");
const lsq_tests = @import("_test/lsq.zig");
const qr_tests = @import("_test/qr.zig");
const tridiag_evd_tests = @import("_test/tridiag_evd.zig");

test "lapack: ReLAPACK's routines through their public names, 2 x 2 smoke tests" {
    const al = testing.allocator;
    const io = check.io;
    const near = struct {
        fn f(want: []const f64, got: []const f64) !void {
            for (want, got) |w, g| try testing.expectApproxEqAbs(w, g, 1e-14);
        }
    }.f;
    // sytrf: A = [4 1; 1 3] is positive definite, so 1 x 1 pivots, no swap
    var s = [_]f64{ 4, 1, 1, 3 };
    var ipiv: [2]Pivot = undefined;
    try testing.expectEqual(@as(?usize, null), try sytrf(al, io, f64, .l, 2, &s, 2, &ipiv));
    try near(&.{ 4, 0.25, 1, 3 - 0.25 }, &s);
    try testing.expectEqualSlices(Pivot, &.{ .of(0, .one), .of(1, .one) }, &ipiv);
    var h = [_]types.Complex64{ .init(4, 0), .init(1, 1), .init(1, -1), .init(3, 0) };
    _ = try hetrf(al, io, types.Complex64, .l, 2, &h, 2, &ipiv);
    try testing.expectApproxEqAbs(@as(f64, 2.5), h[3].re, 1e-14);
    s = .{ 4, 1, 1, 3 };
    _ = try sytrfRook(al, io, f64, .u, 2, &s, 2, &ipiv);
    try testing.expectApproxEqAbs(@as(f64, 3), s[3], 1e-14);
    h = .{ .init(4, 0), .init(1, 1), .init(1, -1), .init(3, 0) };
    _ = try hetrfRook(al, io, types.Complex64, .u, 2, &h, 2, &ipiv);
    try testing.expectApproxEqAbs(@as(f64, 3), h[3].re, 1e-14);
    // sygst, `A x = λ B x`: B = 2 I factored is L = sqrt(2) I, so C = A / 2
    var a = [_]f64{ 4, 2, 2, 6 };
    const l = [_]f64{ @sqrt(2.0), 0, 0, @sqrt(2.0) };
    try sygst(al, io, f64, .ax_equals_lambda_bx, .l, 2, &a, 2, &l, 2);
    try near(&.{ 2, 1 }, &.{ a[0], a[1] });
    try testing.expectApproxEqAbs(@as(f64, 3), a[3], 1e-14);
    var ha = [_]types.Complex64{ .init(4, 0), .init(2, 0), .init(2, 0), .init(6, 0) };
    const hl = [_]types.Complex64{ .init(@sqrt(2.0), 0), .init(0, 0), .init(0, 0), .init(@sqrt(2.0), 0) };
    try hegst(al, io, types.Complex64, .ax_equals_lambda_bx, .u, 2, &ha, 2, &hl, 2);
    try testing.expectApproxEqAbs(@as(f64, 3), ha[3].re, 1e-14);
    // pbtrf: [4 2; 2 5] in upper band storage (kd 1) is U = [2 1; 0 2]
    var ab = [_]f64{ 0, 4, 2, 5 };
    try pbtrf(al, io, f64, .u, 2, 1, &ab, 2);
    try near(&.{ 2, 1, 2 }, &.{ ab[1], ab[2], ab[3] });
    // gbtrf: [1 2; 3 4] (kl = ku = 1, ldab 4) swaps its rows: U = [3 4; 0 2/3]
    var gb = [_]f64{ 0, 0, 1, 3, 0, 2, 4, 0 };
    var gpiv: [2]usize = undefined;
    try testing.expectEqual(@as(?usize, null), try gbtrf(f64, 2, 2, 1, 1, &gb, 4, &gpiv));
    try testing.expectEqualSlices(usize, &.{ 1, 1 }, &gpiv);
    try near(&.{ 3, 1.0 / 3.0, 4, 2.0 / 3.0 }, &.{ gb[2], gb[3], gb[5], gb[6] });
    // trsyl: 2 x + x 3 = 10
    var x = [_]f64{10};
    const ts = try trsyl(al, io, f64, .n, .n, 1, 1, 1, &[_]f64{2}, 1, &[_]f64{3}, 1, &x, 1);
    try near(&.{ 1, 2 }, &.{ ts.scale, x[0] });
    // tgsyl: 2 r + l = 3, r - l = 0 (B = -1, E = 1)
    var c = [_]f64{3};
    var f = [_]f64{0};
    const gs = try tgsyl(al, io, f64, .n, 0, 1, 1, &[_]f64{2}, 1, &[_]f64{-1}, 1, &c, 1, &[_]f64{1}, 1, &[_]f64{1}, 1, &f, 1);
    try near(&.{ 1, 1, 1 }, &.{ gs.scale, c[0], f[0] });
}
