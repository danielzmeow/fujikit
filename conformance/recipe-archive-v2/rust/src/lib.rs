//! A small read/edit/export boundary for FujiKit Recipe Archive v2.
//! Parse the original bytes. Parsing to a Value first can silently lose duplicate keys.
use serde_json::{json, Value};

pub const FORMAT: &str = "fujikit.recipe-archive.v2";
pub const LIMIT: usize = 1 << 20;
type Result<T> = std::result::Result<T, &'static str>;

#[derive(Clone, Debug)]
pub struct Archive(Value);

impl Archive {
    pub fn decode(bytes: &[u8]) -> Result<Self> {
        if bytes.len() > LIMIT {
            return Err("archive exceeds 1 MiB");
        }
        let doc: Value = serde_json::from_slice(bytes).map_err(|_| "invalid JSON")?;
        let extras = doc["extras"].as_object().ok_or("missing extras")?;
        check_tokens(bytes, 3 + 17 + extras.len())?;
        Self::validated(doc)
    }

    fn validated(mut doc: Value) -> Result<Self> {
        let recipe = &doc["recipe"];
        let extras = doc["extras"].as_object().ok_or("missing extras")?;
        if doc["format"] != FORMAT || doc.as_object().map(|o| o.len()) != Some(3) {
            return Err("invalid envelope");
        }
        if recipe.as_object().map(|o| o.len()) != Some(17) {
            return Err("expected one complete v1 recipe");
        }
        check_recipe(recipe)?;
        for (key, value) in extras {
            let ok = match key.as_str() {
                "white_balance" => {
                    recipe["white_balance"] == "Auto"
                        && matches!(value.as_str(), Some("Auto White Priority" | "Underwater"))
                }
                "dynamic_range" => recipe["dynamic_range"] == "DR100" && value == "Auto",
                "smooth_skin" => effect(value),
                "d_range_priority" => value == "Auto" || effect(value),
                "mono_wc" | "mono_mg" => number(value, -18, 18, 1.0),
                _ => false,
            };
            if !ok {
                return Err("unknown extra, invalid value or conflicting fallback");
            }
        }
        // serde_json represents -0 as -0.0. Do not expand integral spellings
        // past the byte cap on export. All values are already range checked.
        for name in ["recipe", "extras"] {
            for value in doc[name]
                .as_object_mut()
                .ok_or("invalid object")?
                .values_mut()
            {
                if let Some(v) = value.as_f64() {
                    if v.fract() == 0.0 {
                        *value = Value::from(v as i32);
                    }
                }
            }
        }
        Ok(Self(doc))
    }

    pub fn pack(recipe: Value, extras: Value) -> Result<Self> {
        let data = json!({"format": FORMAT, "recipe": recipe, "extras": extras});
        // A v1 editor may spell an integer tone as 1.0. Check the size
        // after normalization, just as the wire decoder does on export.
        let archive = Self::validated(data)?;
        archive.encode()?;
        Ok(archive)
    }

    /// Keep extended settings when an existing v1 editor returns the edited look.
    /// Reject an edit that conflicts with a preserved white balance or DR override.
    pub fn replacing_recipe(&self, recipe: Value) -> Result<Self> {
        Self::pack(recipe, self.extras().clone())
    }

    pub fn recipe(&self) -> &Value {
        &self.0["recipe"]
    }
    pub fn extras(&self) -> &Value {
        &self.0["extras"]
    }

    pub fn encode(&self) -> Result<Vec<u8>> {
        let out = serde_json::to_vec(&self.0).map_err(|_| "cannot encode archive")?;
        if out.len() > LIMIT {
            return Err("export exceeds 1 MiB");
        }
        Ok(out)
    }

    pub fn downgrade(&self, allow_lossy: bool) -> Result<(&Value, Vec<&str>)> {
        let mut losses: Vec<_> = self
            .extras()
            .as_object()
            .ok_or("invalid extras")?
            .keys()
            .map(String::as_str)
            .collect();
        losses.sort_unstable();
        if !losses.is_empty() && !allow_lossy {
            return Err("v1 would discard extras");
        }
        Ok((self.recipe(), losses))
    }
}

fn effect(value: &Value) -> bool {
    matches!(value.as_str(), Some("Off" | "Weak" | "Strong"))
}

fn number(value: &Value, min: i32, max: i32, step: f64) -> bool {
    value
        .as_f64()
        .is_some_and(|v| v >= min as f64 && v <= max as f64 && v % step == 0.0)
}

fn check_recipe(r: &Value) -> Result<()> {
    let valid = r["name"].is_string()
        && r["why"].is_string()
        && matches!(
            r["film_sim"].as_str(),
            Some(
                "Provia"
                    | "Velvia"
                    | "Astia"
                    | "Classic Chrome"
                    | "Reala Ace"
                    | "Pro Neg Hi"
                    | "Pro Neg Std"
                    | "Classic Neg"
                    | "Nostalgic Neg"
                    | "Eterna"
                    | "Eterna Bleach Bypass"
                    | "Acros"
                    | "Acros+Ye"
                    | "Acros+R"
                    | "Acros+G"
                    | "Monochrome"
                    | "Monochrome+Ye"
                    | "Monochrome+R"
                    | "Monochrome+G"
                    | "Sepia"
            )
        )
        && matches!(
            r["grain"].as_str(),
            Some("Off" | "Weak Small" | "Strong Small" | "Weak Large" | "Strong Large")
        )
        && effect(&r["color_chrome"])
        && effect(&r["color_chrome_fx_blue"])
        && matches!(
            r["white_balance"].as_str(),
            Some(
                "Auto"
                    | "Auto Ambience"
                    | "Daylight"
                    | "Shade"
                    | "Fluorescent 1"
                    | "Fluorescent 2"
                    | "Fluorescent 3"
                    | "Incandescent"
                    | "Kelvin"
            )
        )
        && ((r["white_balance"] != "Kelvin" && r["kelvin"].as_f64() == Some(0.0))
            || number(&r["kelvin"], 2500, 10000, 10.0))
        && matches!(
            r["dynamic_range"].as_str(),
            Some("DR100" | "DR200" | "DR400")
        )
        && ["wb_shift_r", "wb_shift_b"]
            .iter()
            .all(|k| number(&r[*k], -9, 9, 1.0))
        && ["highlight", "shadow"]
            .iter()
            .all(|k| number(&r[*k], -2, 4, 0.5))
        && ["color", "sharpness", "noise_reduction"]
            .iter()
            .all(|k| number(&r[*k], -4, 4, 1.0))
        && number(&r["clarity"], -5, 5, 1.0);
    if valid {
        Ok(())
    } else {
        Err("invalid v1 recipe")
    }
}

// JSON syntax is already valid. Count unquoted member delimiters to detect
// keys serde_json collapsed. Reject exponents and rounded-away fractions.
fn check_tokens(bytes: &[u8], expected: usize) -> Result<()> {
    let mut members = 0;
    let mut quoted = false;
    let mut iter = bytes.iter().copied().peekable();
    while let Some(byte) = iter.next() {
        match byte {
            b'\\' if quoted => {
                iter.next();
            }
            b'"' => quoted = !quoted,
            _ if quoted => (),
            b':' => members += 1,
            b'e' | b'E' => return Err("expected plain decimal numbers"),
            b'.' => {
                if !matches!(iter.next(), Some(b'0' | b'5')) {
                    return Err("invalid half step");
                }
                while let Some(b'0'..=b'9') = iter.peek() {
                    if iter.next() != Some(b'0') {
                        return Err("invalid precision");
                    }
                }
            }
            _ => (),
        }
    }
    if members != expected {
        return Err("duplicate or nested property");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn v1_editor_at_byte_limit() {
        let original =
            Archive::decode(include_bytes!("../../examples/white-priority.json")).unwrap();
        let mut recipe = original.recipe().clone();
        let padding = LIMIT - original.encode().unwrap().len();
        recipe["name"] = json!(format!(
            "{}{}",
            recipe["name"].as_str().unwrap(),
            "x".repeat(padding)
        ));
        recipe["shadow"] = json!(1.0);
        let edited = original.replacing_recipe(recipe.clone()).unwrap();
        assert_eq!(edited.encode().unwrap().len(), LIMIT);
        assert_eq!(edited.extras(), original.extras());
        recipe["shadow"] = json!(0.5);
        assert!(original.replacing_recipe(recipe).is_err());
        let mut conflict = original.recipe().clone();
        conflict["white_balance"] = json!("Daylight");
        assert!(original.replacing_recipe(conflict).is_err());
    }

    #[test]
    fn edit_and_export() {
        let original =
            Archive::decode(include_bytes!("../../examples/white-priority.json")).unwrap();
        let mut recipe = original.recipe().clone();
        recipe["shadow"] = json!(0.5);
        let edited = Archive::pack(recipe, original.extras().clone()).unwrap();
        let copy = Archive::decode(&edited.encode().unwrap()).unwrap();
        assert_eq!(copy.extras(), original.extras());
        assert_eq!(copy.recipe()["shadow"], 0.5);
        assert!(copy.downgrade(false).is_err());
        assert_eq!(copy.downgrade(true).unwrap().1.len(), 6);
        assert_eq!(
            Archive::pack(copy.recipe().clone(), json!({}))
                .unwrap()
                .downgrade(false)
                .unwrap()
                .0,
            copy.recipe()
        );
    }
}
