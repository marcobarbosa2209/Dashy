
// JS mirror of the client-side LimitGuard (Swift: HereSpeedLimit.swift, Kotlin: HereSpeedLimit.kt). Keep in sync.
export class LimitGuard {
  static CONFIRM_S = 6; static CONFIRM_M = 80; static HOLD_S = +(process.env.HOLD_S ?? 6); static HOLD_M = +(process.env.HOLD_M ?? 150); static CAND_TIMEOUT_S = 30; static SUSPICIOUS_DELTA = +(process.env.SUSP ?? 30);
  constructor(){ this.reset(); }
  reset(){ this.shown=null; this.shownResp=-1; this.lastT=0; this.lastOdo=0; this.cand=null; this.candResps=new Set(); this.candT0=0; this.candOdo0=0; this.candV0=0; }
  static implausibleDrop(from, to, v){ return from!=null && from>=90 && to<=60 && v>80; }
  get needsVerification(){ return this.cand!=null && this.candResps.size<(this.candImplausible?3:2); }
  update(raw, resp, t, odo, v, holdAllowed=true){
    if (raw==null){
      if (this.shown!=null && (!holdAllowed || t-this.lastT > LimitGuard.HOLD_S || odo-this.lastOdo > LimitGuard.HOLD_M)) { this.shown=null; this.cand=null; }
      return this.shown;
    }
    if (raw===this.shown){ this.lastT=t; this.lastOdo=odo; this.shownResp=resp; this.cand=null; return this.shown; }
    if (this.cand!==raw){ this.cand=raw; this.candResps=new Set([resp]); this.candT0=t; this.candOdo0=odo; this.candV0=v; }
    else this.candResps.add(resp);
    let accept;
    const firstImplausible = this.shown==null && raw<=50 && v>90;
    this.candImplausible = LimitGuard.implausibleDrop(this.shown, raw, v) || firstImplausible;
    if (this.shown!=null && !holdAllowed) accept = true;
    else if (this.candImplausible) accept = this.candResps.size>=3 || (this.candResps.size>=2 && (v <= this.candV0-5 || v <= raw+20 || firstImplausible));
    else if (this.shown==null) accept = true;
    else if (resp===this.shownResp) accept = true;   // limit change inside the answer that gave the current limit: a sign on the same road
    else if (Math.abs(raw-this.shown) < LimitGuard.SUSPICIOUS_DELTA) accept = true; // ordinary change (e.g. 120 -> 100): no reason to doubt it
    else accept = this.candResps.size>=2 || (t-this.candT0 >= LimitGuard.CONFIRM_S && odo-this.candOdo0 >= LimitGuard.CONFIRM_M);
    if (accept){ this.shown=raw; this.shownResp=resp; this.lastT=t; this.lastOdo=odo; this.cand=null; }
    else if (t-this.candT0 > LimitGuard.CAND_TIMEOUT_S) this.cand=null;
    return this.shown;
  }
}
