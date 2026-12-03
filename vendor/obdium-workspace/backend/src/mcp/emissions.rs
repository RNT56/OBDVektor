//! Permission for one live Mac connection. Only the fixed emissions service can use it.
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::{Arc, Mutex, Weak},
};

use serde_json::{json, Value};

use super::ObdSource;
use crate::{
    diagnostics::{complete_emissions_frames, Framing},
    Command, OBD,
};

pub type ReceiptSink = Arc<dyn Fn(&str, &Value) -> Result<(), String> + Send + Sync>;

struct Grant {
    vehicle: Weak<Mutex<OBD>>,
    ticket: String,
    running: bool,
    receipt: Option<(String, Value)>,
}

#[derive(Default)]
pub struct DirectEmissions {
    grant: Mutex<Option<Grant>>,
}

fn next_ticket() -> String {
    format!("{:032x}", rand::random::<u128>())
}

fn live(obd: &OBD) -> bool {
    !obd.replay_requests
        && obd.vehicle_responding()
        && obd.is_connected()
        && obd.serial_port_name().is_some_and(|p| p != "DEMO MODE")
}

impl DirectEmissions {
    pub fn enable(&self, vehicle: &Arc<Mutex<OBD>>, obd: &OBD) -> Result<(), String> {
        if !live(obd) {
            return Err("Connect a live vehicle before enabling direct emissions clears.".into());
        }
        let mut slot = self.grant.lock().unwrap();
        if !slot
            .as_ref()
            .is_some_and(|g| g.vehicle.ptr_eq(&Arc::downgrade(vehicle)))
        {
            *slot = Some(Grant {
                vehicle: Arc::downgrade(vehicle),
                ticket: next_ticket(),
                running: false,
                receipt: None,
            });
        }
        Ok(())
    }

    pub fn revoke(&self) {
        self.grant.lock().unwrap().take();
    }

    pub fn status(&self, vehicle: &Arc<Mutex<OBD>>) -> Value {
        let slot = self.grant.lock().unwrap();
        match slot
            .as_ref()
            .filter(|g| g.vehicle.ptr_eq(&Arc::downgrade(vehicle)))
        {
            Some(g) => json!({"enabled": true, "ticket": g.ticket, "in_progress": g.running}),
            None => json!({"enabled": false}),
        }
    }

    pub(super) fn execute(
        &self,
        source: &ObdSource,
        ticket: &str,
        client: &str,
        sink: &ReceiptSink,
    ) -> Result<Value, String> {
        let vehicle = source().ok_or("Connect a live vehicle first.")?;
        let mut obd = vehicle.lock().unwrap_or_else(|p| p.into_inner());
        let current = || source().is_some_and(|v| Arc::ptr_eq(&v, &vehicle));
        let target = Arc::downgrade(&vehicle);
        let denied = "Direct emissions clearing is disabled or this ticket has expired.";
        {
            let slot = self.grant.lock().unwrap();
            let g = slot
                .as_ref()
                .filter(|g| g.vehicle.ptr_eq(&target))
                .ok_or(denied)?;
            if !current() || !live(&obd) {
                return Err(denied.into());
            }
            if let Some((old, receipt)) = &g.receipt {
                if old == ticket {
                    return Ok(receipt.clone());
                }
            }
            if g.ticket != ticket || g.running {
                return Err(denied.into());
            }
        }

        // Find responding ECUs before dispatch so a silent participant is visible in the receipt.
        let expected: BTreeSet<_> = frames(&mut obd, Command::new_pid(b"0100"))
            .into_iter()
            .filter(|(_, p, _)| p.starts_with(&[0x41, 0x00]) && p.len() == 6)
            .map(|(ecu, _, _)| ecu)
            .collect();
        if expected.is_empty() {
            return Err(
                "The vehicle did not answer the connection check. No emissions clear was sent."
                    .into(),
            );
        }
        let sent = {
            let mut slot = self.grant.lock().unwrap();
            let g = slot
                .as_mut()
                .filter(|g| g.vehicle.ptr_eq(&target) && g.ticket == ticket && !g.running)
                .ok_or(denied)?;
            if !current() || !live(&obd) {
                return Err(denied.into());
            }
            g.running = true;
            obd.send_command(&mut Command::new_svc(b"04"))
        };
        let reply = sent.and_then(|_| obd.read_until(b'>'));
        let mut receipt = clear_receipt(expected, reply.as_deref().unwrap_or_default());
        if let Err(e) = reply {
            receipt["error"] = json!(e.to_string());
        }
        receipt["ticket"] = json!(ticket);
        receipt["rescan"] = rescan(&mut obd);
        drop(obd);
        match sink(client, &receipt) {
            Ok(()) => receipt["audit_recorded"] = json!(true),
            Err(error) => {
                receipt["audit_recorded"] = json!(false);
                receipt["audit_error"] = json!(error);
            }
        }
        if let Some(g) = self
            .grant
            .lock()
            .unwrap()
            .as_mut()
            .filter(|g| g.vehicle.ptr_eq(&target) && g.ticket == ticket)
        {
            g.running = false;
            g.receipt = Some((
                std::mem::replace(&mut g.ticket, next_ticket()),
                receipt.clone(),
            ));
        }
        Ok(receipt)
    }
}

fn frames(obd: &mut OBD, mut request: Command) -> Vec<(String, Vec<u8>, Framing)> {
    if obd.send_command(&mut request).is_err() {
        return Vec::new();
    }
    complete_emissions_frames(&obd.read_until(b'>').unwrap_or_default())
}

fn ecu_name(ecu: &str) -> &str {
    if ecu.is_empty() {
        "unidentified"
    } else {
        ecu
    }
}

fn clear_receipt(expected: BTreeSet<String>, raw: &str) -> Value {
    let mut replies: BTreeMap<_, _> = expected
        .into_iter()
        .map(|e| (e, ("noResponse", None)))
        .collect();
    for (ecu, payload, _) in complete_emissions_frames(raw) {
        let outcome = match payload.as_slice() {
            [0x44] => ("accepted", None),
            [0x7f, 0x04, 0x78] => ("unconfirmed", Some(0x78)),
            [0x7f, 0x04, code] => ("declined", Some(*code)),
            _ => continue,
        };
        let final_response = replies
            .get(&ecu)
            .is_some_and(|(state, _)| matches!(*state, "accepted" | "declined"));
        if outcome.0 == "unconfirmed" && final_response {
            continue;
        }
        if !replies
            .get(&ecu)
            .is_some_and(|(state, _)| *state == "declined")
        {
            replies.insert(ecu, outcome);
        }
    }
    let accepted = replies
        .values()
        .filter(|(state, _)| *state == "accepted")
        .count();
    let declined = replies
        .values()
        .filter(|(state, _)| *state == "declined")
        .count();
    let outcome = if accepted > 0 && accepted == replies.len() {
        "completed"
    } else if accepted > 0 {
        "partial"
    } else if declined > 0 {
        "declined"
    } else {
        "unconfirmed"
    };
    let ecus: Vec<_> = replies
        .into_iter()
        .map(|(ecu, (state, code))| {
            let mut row = json!({"ecu": ecu_name(&ecu), "outcome":state});
            if let Some(code) = code {
                row["negative_response_code"] = json!(code);
            }
            row
        })
        .collect();
    json!({"outcome":outcome,"ecus":ecus})
}

fn rescan(obd: &mut OBD) -> Value {
    let mut memories = serde_json::Map::new();
    let mut scanned = Vec::new();
    for (name, request, service) in [
        ("stored", b"03", 0x43),
        ("pending", b"07", 0x47),
        ("permanent", b"0A", 0x4a),
    ] {
        let mut rows = Vec::new();
        for (ecu, p, framing) in frames(obd, Command::new_svc(request)) {
            if p.first() != Some(&service) {
                continue;
            }
            let pairs = if framing != Framing::IsoTp && p.len() == 7 {
                &p[1..]
            } else if framing != Framing::Legacy && p.len() >= 2 && p.len() == 2 + 2 * p[1] as usize
            {
                &p[2..]
            } else {
                continue;
            };
            let codes: Vec<_> = pairs
                .chunks_exact(2)
                .filter_map(|b| {
                    crate::diagnostics::TroubleCode::from_bytes(b[0], b[1], service == 0x4a)
                })
                .map(|c| {
                    scanned.push(crate::explain::ScannedCode {
                        code: c.dtc.clone(),
                        status: name.to_ascii_uppercase(),
                        description: c.description,
                    });
                    c.dtc
                })
                .collect();
            rows.push(json!({"ecu":ecu_name(&ecu),"codes":codes}));
        }
        memories.insert(
            name.into(),
            json!({"answered":!rows.is_empty(), "ecus":rows}),
        );
    }
    let mut readiness = Vec::new();
    for (ecu, p, _) in frames(obd, Command::new_pid(b"0101")) {
        if let [0x41, 0x01, a, b, c, d] = p.as_slice() {
            readiness.push(
                json!({"ecu":ecu_name(&ecu), "mil_on":a & 0x80 != 0, "dtc_count":a & 0x7f,
                "ignition": if b & 8 == 0 { "spark" } else { "compression" },
                "continuous_supported": b & 7, "continuous_incomplete": (b >> 4) & 7,
                "noncontinuous_supported":c, "noncontinuous_incomplete":d}),
            );
        }
    }
    let mil = if readiness.is_empty() {
        None
    } else {
        Some(readiness.iter().any(|r| r["mil_on"] == true))
    };
    crate::explain::remember_codes(scanned, mil);
    json!({"memories":memories,"readiness":{"answered":!readiness.is_empty(),"ecus":readiness}})
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_a_complete_final_acknowledgment_confirms_a_clear() {
        let expected = || BTreeSet::from(["7E8".to_owned()]);
        for raw in ["NO DATA", "7E8 02 44", "7E8 03 7F 04 78", "7E8 01 43"] {
            assert_eq!(clear_receipt(expected(), raw)["outcome"], "unconfirmed");
        }
        let raw = "7E8 03 7F 04 78\r7E8 01 44";
        assert_eq!(clear_receipt(expected(), raw)["outcome"], "completed");
        let bare = clear_receipt(BTreeSet::new(), "44\r");
        assert_eq!(bare["ecus"][0]["ecu"], "unidentified");
        assert_eq!(bare["outcome"], "completed");
    }
}
