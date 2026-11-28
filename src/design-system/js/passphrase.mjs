// A passphrase a person can remember and type: five words from this list, joined
// by spaces. The list is exactly 256 words, so one random byte picks a word with
// no modulo bias, and five words carry 40 bits.

export const WORDS = [

  'acorn', 'amber', 'anchor', 'apple', 'apron', 'arrow', 'aspen', 'atlas',
  'badge', 'bagel', 'baker', 'bamboo', 'banjo', 'barley', 'basin', 'beacon',
  'beetle', 'bellow', 'bench', 'berry', 'binder', 'birch', 'bishop', 'blanket',
  'blossom', 'bluebell', 'board', 'bonnet', 'border', 'bottle', 'boulder', 'bramble',
  'brass', 'breeze', 'brick', 'bridge', 'bronze', 'brook', 'brush', 'bucket',
  'budget', 'bulb', 'bundle', 'burrow', 'butter', 'button', 'cabin', 'cactus',
  'candle', 'canoe', 'canvas', 'cargo', 'carpet', 'carrot', 'castle', 'cedar',
  'cello', 'chalk', 'cherry', 'chess', 'chime', 'cider', 'cinder', 'circle',
  'clay', 'clever', 'cliff', 'clover', 'coast', 'cobalt', 'coffee', 'comet',
  'compass', 'copper', 'coral', 'cotton', 'cradle', 'crane', 'crater', 'crayon',
  'creek', 'crescent', 'cricket', 'crown', 'crystal', 'cube', 'curtain', 'cushion',
  'daisy', 'dapple', 'dawn', 'decoy', 'delta', 'denim', 'desert', 'diamond',
  'dinner', 'dolphin', 'dome', 'donkey', 'dragon', 'drum', 'dune', 'eagle',
  'easel', 'echo', 'ember', 'emerald', 'engine', 'escort', 'falcon', 'fable',
  'feather', 'fennel', 'fern', 'ferry', 'fiddle', 'field', 'fig', 'filter',
  'finch', 'fjord', 'flannel', 'flint', 'flower', 'flute', 'fossil', 'fountain',
  'fox', 'frame', 'frost', 'galley', 'garden', 'garlic', 'garnet', 'gauge',
  'gecko', 'ginger', 'glacier', 'glass', 'globe', 'glove', 'granite', 'grape',
  'grove', 'guitar', 'gull', 'hammock', 'harbor', 'harp', 'harvest', 'hazel',
  'helmet', 'heron', 'hexagon', 'hickory', 'hollow', 'honey', 'hoop', 'horizon',
  'horse', 'hunter', 'island', 'ivory', 'jacket', 'jasmine', 'jasper', 'jelly',
  'jewel', 'jigsaw', 'journal', 'juniper', 'kettle', 'kite', 'kitten', 'koala',
  'ladder', 'lagoon', 'lantern', 'lark', 'latte', 'lattice', 'leaf', 'lemon',
  'lentil', 'leopard', 'lilac', 'linen', 'lizard', 'lobster', 'locket', 'lonely',
  'lotus', 'lumber', 'lunar', 'lychee', 'magnet', 'mallow', 'maple', 'marble',
  'meadow', 'melon', 'mentor', 'mercury', 'mermaid', 'metal', 'meteor', 'mint',
  'mirror', 'mitten', 'mosaic', 'moss', 'moth', 'mountain', 'mule', 'mustard',
  'napkin', 'nectar', 'needle', 'nest', 'nickel', 'noodle', 'north', 'nutmeg',
  'oasis', 'ocean', 'olive', 'onion', 'opal', 'orbit', 'orchid', 'osprey',
  'otter', 'owl', 'oyster', 'paddle', 'palace', 'pantry', 'papaya', 'paprika',
  'parrot', 'pastel', 'patio', 'pebble', 'pelican', 'pencil', 'pepper', 'petal',
  'piano', 'pigeon', 'pillow', 'pilot', 'pine', 'piston', 'plateau', 'plum',
];

// One byte per word: 256 words is exactly 8 bits, so the selection is uniform.
export function passphrase(count = 5) {
  const bytes = new Uint8Array(count);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => WORDS[byte]).join(' ');
}
