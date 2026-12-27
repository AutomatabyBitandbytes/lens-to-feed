import fcntl
import hashlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from analyzer import curator as c


def response(*indices):
    return {'posts':[dict(images=list(indices) or [1],title='A walk',caption='Evening light',
                          hashtags=['#Travel','Travel','Evening'])]}


class FillMissing(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.project = Path(tmp.name)
        self.path = self.project/'project.json'
        self.backup = self.project/'project.json.bak'
        self.args = ['photo-curator','--project',str(self.project),'--fill-missing']
        (self.project/'thumbnails').mkdir()
        images = []
        for n in range(4):
            digest = str(n)*64
            thumb = f'thumbnails/{digest}.jpg'
            (self.project/thumb).touch()
            images.append(dict(id=str(n),filename=f'{n}.jpg',sha256=digest,thumbnail=thumb,
                               source_directory='/unavailable',flags=[],excluded=False))
        images[3].update(sha256=images[0]['sha256'],thumbnail=images[0]['thumbnail'],duplicate_of='0')
        posts = [dict(id='new',image_ids=['2','0'],type='carousel',title=' ',caption=None,
                      hashtags=[' '],location={'name':'Kyoto'},average_score=83.5,caption_pending=True),
                 dict(id='partial',image_ids=['3'],type='single',caption='My caption',hashtags=['Mine'],location={'city':'Tokyo'},
                      caption_pending=False),
                 dict(id='done',image_ids=['1'],type='single',title='Original',caption='Saved',
                      hashtags=['Original'],location={'country':'Japan'},caption_pending=False)]
        for post in posts:
            post["posted"] = False
        self.doc = dict(schema_version='1.0',project_id='test',images=images,posts=posts,
                        summary=dict(pending_captions=1),unassigned=[],errors=[])
        self.path.write_text(json.dumps(self.doc))
        self.stderr = self.enterContext(patch('sys.stderr',new=io.StringIO()))
        self.enterContext(patch('sys.argv',self.args))
        self.model = self.enterContext(patch.object(c,'model',return_value='local'))
        self.infer = self.enterContext(patch.object(c,'infer',return_value=response()))

    def test_fill_and_repeat(self):
        self.args.append('--progress')
        original = self.path.read_bytes()
        self.infer.side_effect = [response(2,1),response()]
        with patch.object(c,'scan',side_effect=AssertionError), patch.object(c,'location',side_effect=AssertionError):
            result = c.main()
        self.assertEqual(result,dict(posts=3,eligible_posts=2,updated_posts=2,skipped_posts=1,
                                     titles_filled=2,captions_filled=1,hashtags_filled=1,locations_filled=0,
                                     remaining_incomplete=0,errors=0))
        self.assertEqual(self.backup.read_bytes(),original)
        self.assertIn('Posts [1/2]',self.stderr.getvalue())
        first,second = self.infer.call_args_list
        self.assertEqual([i['id'] for i in first.args[2]],['2','0'])
        self.assertIn('Kyoto',first.args[3])
        self.assertIn('My caption',second.args[3])
        self.assertTrue(first.kwargs['caption'])
        self.doc['posts'][0].update(title='A walk',caption='Evening light',hashtags=['Travel','Evening'],
                                    caption_pending=False)
        self.doc['posts'][1]['title'] = 'A walk'
        self.doc['summary']['pending_captions'] = 0
        self.assertEqual(json.loads(self.path.read_text()),self.doc)
        self.assertFalse((self.project/'review.html').exists())
        before = self.path.stat().st_mtime_ns
        self.assertEqual(c.main()['eligible_posts'],0)
        self.assertEqual(self.path.stat().st_mtime_ns,before)
        self.assertEqual(self.backup.read_bytes(),original)
        self.model.assert_called_once()
        self.assertEqual(self.infer.call_count,2)

    def test_missing_preview_then_retry(self):
        review = self.project/'review.html'
        review.write_text('old snapshot')
        preview = self.project/self.doc['images'][2]['thumbnail']
        preview.unlink()
        self.assertEqual(c.main()['errors'],1)
        posts = json.loads(self.path.read_text())['posts']
        self.assertEqual(posts[0],self.doc['posts'][0])
        self.assertEqual(posts[1]['title'],'A walk')
        preview.touch()
        self.infer.return_value = response(1,2)
        self.assertEqual(c.main()['remaining_incomplete'],0)
        self.assertEqual(review.read_text(),'old snapshot')
        self.assertEqual(self.infer.call_count,2)

    def test_invalid_results_are_retryable(self):
        original = self.path.read_bytes()
        self.infer.side_effect = [response(1,1),dict(posts=[dict(images=[1],caption='ok',hashtags=['ok'])]),
                                  response(1,2),response()]
        self.assertEqual(c.main()['remaining_incomplete'],2)
        self.assertEqual(self.path.read_bytes(),original)
        self.assertFalse(self.backup.exists())
        self.assertEqual(c.main()['updated_posts'],2)

    def test_cache_respects_manual_context(self):
        self.doc['posts'][0].update(title='Saved',caption='Mine',hashtags=None)
        self.doc['posts'][1].update(title='Title',caption='  ')
        self.path.write_text(json.dumps(self.doc))
        self.infer.side_effect = [response(1,2),response()]
        result = c.main()
        self.assertEqual(result['hashtags_filled'],1)
        self.assertEqual(result['captions_filled'],1)
        posts = json.loads(self.path.read_text())['posts']
        self.assertEqual(posts[0]['caption'],'Mine')
        self.assertEqual(posts[1]['hashtags'],['Mine'])
        self.doc['posts'][0]['caption'] = 'Changed'
        self.doc['model'] = 'local'
        self.path.write_text(json.dumps(self.doc))
        self.model.side_effect = OSError('offline')
        result = c.main()
        self.assertEqual(result['updated_posts'],1)
        self.assertEqual(result['errors'],1)
        self.assertIsNone(json.loads(self.path.read_text())['posts'][0]['hashtags'])

    def test_location_only_and_preserve_saved_places(self):
        first,second,third = self.doc['posts']
        first.update(title='Paris',caption='My trip',hashtags=['Mine'],location={'name':'  '},caption_pending=False)
        second['title'] = 'Tokyo'
        self.doc['images'][2]['location'] = dict(landmark='Louvre',city='Paris',country='France')
        self.doc['images'][0]['location'] = dict(landmark='Eiffel Tower',city='Paris',country='France')
        self.doc['summary']['pending_captions'] = 0
        self.path.write_text(json.dumps(self.doc))
        self.infer.return_value = {'posts':[{'location':{'city':'Paris'}}]}
        result = c.main()
        self.assertEqual(result['locations_filled'],1)
        self.assertEqual(result['remaining_incomplete'],0)
        first['location'] = {'city':'Paris'}
        self.assertEqual(json.loads(self.path.read_text()),self.doc)
        self.assertIn('Louvre',self.infer.call_args.args[3])
        self.assertIn('Eiffel Tower',self.infer.call_args.args[3])
        self.assertEqual(c.main()['eligible_posts'],0)
        self.infer.assert_called_once()

    def test_unsupported_location_keeps_text_and_allows_retry(self):
        first,second,_ = self.doc['posts']
        first['location'] = None
        self.doc['images'][0]['location'] = {'country':'Japan'}
        second['title'] = 'Tokyo'
        self.path.write_text(json.dumps(self.doc))
        generated = response(2,1)
        generated['posts'][0]['location'] = {'city':'Kyoto'}
        self.infer.side_effect = [generated,{'posts':[{'location':None}]},
                                  {'posts':[{'location':{'country':'Japan'}}]}]
        result = c.main()
        self.assertEqual(result['locations_filled'],0)
        self.assertEqual(result['remaining_incomplete'],1)
        saved = json.loads(self.path.read_text())['posts'][0]
        self.assertEqual(saved['caption'],'Evening light')
        self.assertIsNone(saved['location'])
        before = self.path.read_bytes()
        self.assertEqual(c.main()['updated_posts'],0)
        self.assertEqual(self.path.read_bytes(),before)
        self.assertEqual(c.main()['locations_filled'],1)

    def test_skip_posted_and_upgrade_missing_flag(self):
        posted,legacy,_ = self.doc['posts']
        posted.update(posted=True,publisher_id='external')
        del legacy['posted']
        self.path.write_text(json.dumps(self.doc))
        result = c.main()
        self.assertEqual(result['eligible_posts'],1)
        self.assertEqual(result['skipped_posts'],2)
        self.infer.assert_called_once()
        saved = json.loads(self.path.read_text())['posts']
        self.assertEqual(saved[0],posted)
        self.assertIs(saved[1]['posted'],False)
        self.model.reset_mock()
        before = self.path.read_bytes()
        self.assertEqual(c.main()['remaining_incomplete'],0)
        self.model.assert_not_called()
        self.assertEqual(self.path.read_bytes(),before)

    def test_refresh_reuses_generation_by_id_and_reads_current_preview(self):
        self.doc['posts'][0]['posted'] = True
        self.path.write_text(json.dumps(self.doc))
        self.assertEqual(c.main()['updated_posts'],1)
        item = self.doc['images'][3]
        item['sha256'] = hashlib.sha256(b'edited').hexdigest()
        item['thumbnail'] = f"thumbnails/{item['sha256']}.jpg"
        (self.project/item['thumbnail']).write_bytes(b'edited preview')
        self.path.write_text(json.dumps(self.doc))
        self.assertEqual(c.main()['updated_posts'],1)
        self.infer.assert_called_once()
        self.doc['posts'][1]['caption'] = 'Different context'
        self.path.write_text(json.dumps(self.doc))
        self.assertEqual(c.main()['updated_posts'],1)
        self.assertEqual(self.infer.call_count,2)
        self.assertEqual(self.infer.call_args.args[2][0]['thumbnail'],item['thumbnail'])

    def test_cli_and_lock(self):
        for extra in (['--input','photos'],['--no-llm'],['--codex-location-fallback']):
            with patch.object(sys,'argv',self.args+extra), self.assertRaises(SystemExit):
                c.main()
        with (self.project/'.lock').open('a') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX)
            with self.assertRaises(BlockingIOError):
                c.main()
        self.path.rename(self.project/'analysis.json')
        with self.assertRaisesRegex(ValueError,'project.json'):
            c.main()
        self.model.assert_not_called()
