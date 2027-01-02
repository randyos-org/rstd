//! Conversions of a `UnitizedValue` to other units: two values to common
//! units (`unifyUnits`), and one to the units given (`toUnit`).

const rstd = @import("rstd");
const units = rstd.units;

const UnitError = units.UnitError;
const UnitizedValue = units.UnitizedValue;
const UnifyOptions = units.UnifyOptions;
const TimeUnits = units.TimeUnits;
const DistUnits = units.DistUnits;
const MassUnits = units.MassUnits;
const AngleUnits = units.AngleUnits;
const _rad = AngleUnits.rad;

fn eql(a: anytype, b: @TypeOf(a)) bool {
    if (a == null) return b == null;
    if (b == null) return false;
    return a.? == b.?;
}

/// Both values in common units: the defaults where both have a unit and
/// they differ, else whichever is set. With `reduce_angle`, the product
/// or quotient of an angle and a distance drops one angle power, the
/// angle taken as radians.
pub fn unifyUnits(self: UnitizedValue, other_: UnitizedValue, opts: UnifyOptions) UnitError!struct { UnitizedValue, UnitizedValue } {
    var me = self;
    var other = other_;
    var tu = me.tu;
    const td = me.td;
    var du = me.du;
    const dd = me.dd;
    var mu = me.mu;
    const md = me.md;
    var au = me.au;
    const ad = me.ad;
    const vtu = other.tu;
    const vtd = other.td;
    const vdu = other.du;
    const vdd = other.dd;
    const vmu = other.mu;
    const vmd = other.md;
    var vau = other.au;
    const vad = other.ad;
    if (opts.match_dims and (td != vtd or dd != vdd or md != vmd or ad != vad)) return error.UnitError;
    var conv = false;
    const nd = !(td != 0 or dd != 0 or md != 0 or ad != 0);
    const vnd = !(vtd != 0 or vdd != 0 or vmd != 0 or vad != 0);
    if (!eql(tu, vtu) or opts.force_defaults or opts.force_my_units) {
        conv = true;
        if (!opts.force_my_units) {
            if (opts.force_defaults or (tu != null and vtu != null)) {
                tu = units.tu_default;
            } else {
                tu = tu orelse vtu;
            }
        }
    }
    if (!eql(du, vdu) or opts.force_defaults or opts.force_my_units) {
        conv = true;
        if (!opts.force_my_units) {
            if (opts.force_defaults or (du != null and vdu != null)) {
                du = units.du_default;
            } else {
                du = du orelse vdu;
            }
        }
    }
    if (!eql(mu, vmu) or opts.force_defaults or opts.force_my_units) {
        conv = true;
        if (!opts.force_my_units) {
            if (opts.force_defaults or (mu != null and vmu != null)) {
                mu = units.mu_default;
            } else {
                mu = mu orelse vmu;
            }
        }
    }
    if (opts.reduce_angle) {
        // if we are combining a distance and an angle, the result
        // is a distance and the angle must be radians.  But don't do this
        // if both have a distance (or angle) because what the heck
        // is that anyways with both units in one?
        // Even if they have opposite signs, this still becomes a distance.
        // The distance dimension should stay the same since it's a
        // one-for-one trade, but we lose an angle dimension.
        // Pre-compute this conversion before the big conv finish, but no
        // need to set the conv flag since we already did it.
        if (!(ad != 0 and vad != 0) and !(dd != 0 and vdd != 0) and
            ((ad != 0 and vdd != 0) or (dd != 0 and vad != 0)))
        {
            if (ad > 0) {
                me = try me.toUnit(null, null, null, _rad);
                me.ad -= 1;
                if (me.ad == 0) {
                    au = null;
                    me.au = null;
                }
            } else if (ad < 0) {
                me = try me.toUnit(null, null, null, _rad);
                me.ad += 1;
                if (me.ad == 0) {
                    au = null;
                    me.au = null;
                }
            } else if (vad > 0) {
                other = try other.toUnit(null, null, null, _rad);
                other.ad -= 1;
                if (other.ad == 0) {
                    vau = null;
                    other.au = null;
                }
            } else if (vad < 0) {
                other = try other.toUnit(null, null, null, _rad);
                other.ad += 1;
                if (other.ad == 0) {
                    vau = null;
                    other.au = null;
                }
            }
        }
    }
    // now we can convert any remaining angles
    if ((!nd and !vnd and !eql(au, vau)) or opts.force_defaults or opts.force_my_units) {
        conv = true;
        if (!opts.force_my_units) {
            if (opts.force_defaults or (au != null and vau != null)) {
                au = units.au_default;
            } else {
                au = au orelse vau;
            }
        }
    }
    if (conv) {
        me = try me.toUnit(tu, du, mu, au);
        other = try other.toUnit(tu, du, mu, au);
    }
    return .{ me, other };
}

/// The value in each unit given; a null unit stays as it is.
pub fn toUnit(self: UnitizedValue, tu_: ?TimeUnits, du_: ?DistUnits, mu_: ?MassUnits, au_: ?AngleUnits) UnitError!UnitizedValue {
    var v = self.value;
    const oldtu = self.tu;
    const td = self.td;
    const olddu = self.du;
    const dd = self.dd;
    const oldmu = self.mu;
    const md = self.md;
    const oldau = self.au;
    const ad = self.ad;
    var tu = tu_;
    var du = du_;
    var mu = mu_;
    var au = au_;

    if (tu != null and !eql(tu, oldtu)) {
        if (td > 0) {
            for (0..@abs(td)) |_| v = units.toOutTimeUnits(v, tu.?, oldtu.?);
        } else if (td < 0) {
            for (0..@abs(td)) |_| v = units.toOutPerTimeUnits(v, tu.?, oldtu.?);
        } else {
            tu = null;
        }
    } else if (oldtu != null) {
        tu = oldtu;
    }

    if (du != null and !eql(du, olddu)) {
        if (dd > 0) {
            for (0..@abs(dd)) |_| v = units.toOutDistUnits(v, du.?, olddu.?);
        } else if (dd < 0) {
            for (0..@abs(dd)) |_| v = units.toOutPerDistUnits(v, du.?, olddu.?);
        } else {
            du = null;
        }
    } else if (olddu != null) {
        du = olddu;
    }

    if (mu != null and !eql(mu, oldmu)) {
        if (md > 0) {
            for (0..@abs(md)) |_| v = units.toOutMassUnits(v, mu.?, oldmu.?);
        } else if (md < 0) {
            for (0..@abs(md)) |_| v = units.toOutPerMassUnits(v, mu.?, oldmu.?);
        } else {
            mu = null;
        }
    } else if (oldmu != null) {
        mu = oldmu;
    }

    if (au != null and !eql(au, oldau)) {
        if (ad > 0) {
            for (0..@abs(ad)) |_| v = units.toOutAngleUnits(v, au.?, oldau.?);
        } else if (ad < 0) {
            for (0..@abs(ad)) |_| v = units.toOutPerAngleUnits(v, au.?, oldau.?);
        } else if (au.? == _rad) {
            if (oldau != null and oldau.? != _rad) return error.UnitError;
            // ad = 1
            // don't set ad to 1 by default, only do this if the dimension
            // gets added
            au = null;
        } else {
            au = null;
        }
    } else if (oldau != null) {
        au = oldau;
    }

    return .init(v, .{ .tu = tu, .td = td, .du = du, .dd = dd, .mu = mu, .md = md, .au = au, .ad = ad });
}
