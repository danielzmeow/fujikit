export const format: 'fujikit.recipe-archive.v2';
type Effect = 'Off' | 'Weak' | 'Strong';
export interface Recipe {
  name: string;
  film_sim: 'Provia' | 'Velvia' | 'Astia' | 'Classic Chrome' | 'Reala Ace' | 'Pro Neg Hi' |
    'Pro Neg Std' | 'Classic Neg' | 'Nostalgic Neg' | 'Eterna' | 'Eterna Bleach Bypass' |
    'Acros' | 'Acros+Ye' | 'Acros+R' | 'Acros+G' | 'Monochrome' | 'Monochrome+Ye' |
    'Monochrome+R' | 'Monochrome+G' | 'Sepia';
  grain: 'Off' | 'Weak Small' | 'Strong Small' | 'Weak Large' | 'Strong Large';
  color_chrome: Effect;
  color_chrome_fx_blue: Effect;
  white_balance: 'Auto' | 'Auto Ambience' | 'Daylight' | 'Shade' | 'Fluorescent 1' |
    'Fluorescent 2' | 'Fluorescent 3' | 'Incandescent' | 'Kelvin';
  kelvin: number;
  wb_shift_r: number;
  wb_shift_b: number;
  dynamic_range: 'DR100' | 'DR200' | 'DR400';
  highlight: number;
  shadow: number;
  color: number;
  sharpness: number;
  noise_reduction: number;
  clarity: number;
  why: string;
}
export interface Extras {
  white_balance?: 'Auto White Priority' | 'Underwater';
  dynamic_range?: 'Auto';
  smooth_skin?: Effect;
  d_range_priority?: Effect | 'Auto';
  mono_wc?: number;
  mono_mg?: number;
}
export interface Archive { format: typeof format; recipe: Recipe; extras: Extras }
export function decode(input: string | Uint8Array): Archive;
export function encode(doc: Archive): string;
export function pack(recipe: Recipe, extras?: Extras): Archive;
export function downgrade(doc: Archive, options?: { allowLossy?: boolean }): { recipe: Recipe; dropped: (keyof Extras)[] };
