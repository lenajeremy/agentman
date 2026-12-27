import test from 'node:test'
import assert from 'node:assert/strict'
import { inFolder } from '../src/paths'

test('a file is named by where it is in the project', () => {
  assert.equal(inFolder('/w/shop/src/main.kr', '/w/shop'), 'src/main.kr')
  assert.equal(inFolder('/w/shop/src', '/w/shop/'), 'src')
  assert.equal(inFolder('/w/shop', '/w/shop'), '')
  // Beside it, with a name that starts the same.
  assert.equal(inFolder('/w/shopping/a.kr', '/w/shop'), '/w/shopping/a.kr')
  assert.equal(inFolder('/lib/a.kr', '/w/shop'), '/lib/a.kr')
  assert.equal(inFolder('/lib/a.kr', ''), '/lib/a.kr')
})
