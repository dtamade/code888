import json,sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
LOG=sys.argv[2]
def sse(h,event,obj):
    h.wfile.write(('event: '+event+'\ndata: '+json.dumps(obj)+'\n\n').encode())
class H(BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_POST(self):
        n=int(self.headers.get('Content-Length','0')); raw=self.rfile.read(n)
        try: body=json.loads(raw or b'{}')
        except Exception: body={}
        with open(LOG,'a') as f:
            f.write(json.dumps({'path':self.path,'auth':self.headers.get('Authorization') or self.headers.get('x-api-key'),'model':body.get('model'),'stream':body.get('stream')})+'\n')
        if self.path.endswith('/chat/completions'):
            if body.get('stream'):
                self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
                self.wfile.write(b'data: '+json.dumps({'id':'stub','object':'chat.completion.chunk','created':0,'model':body.get('model','stub'),'choices':[{'index':0,'delta':{'role':'assistant','content':'PONG'},'finish_reason':None}]}).encode()+b'\n\n')
                self.wfile.write(b'data: '+json.dumps({'id':'stub','object':'chat.completion.chunk','created':0,'model':body.get('model','stub'),'choices':[{'index':0,'delta':{},'finish_reason':'stop'}]}).encode()+b'\n\n')
                self.wfile.write(b'data: [DONE]\n\n'); self.wfile.flush(); return
            out={'id':'stub','object':'chat.completion','created':0,'model':body.get('model','stub'),'choices':[{'index':0,'message':{'role':'assistant','content':'PONG'},'finish_reason':'stop'}],'usage':{'prompt_tokens':1,'completion_tokens':1,'total_tokens':2}}
            b=json.dumps(out).encode(); self.send_response(200); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b); return
        if self.path.endswith('/messages'):
            if body.get('stream'):
                self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
                sse(self,'message_start',{'type':'message_start','message':{'id':'msg_stub','type':'message','role':'assistant','model':body.get('model','stub'),'content':[],'stop_reason':None,'stop_sequence':None,'usage':{'input_tokens':1,'output_tokens':0}}})
                sse(self,'content_block_start',{'type':'content_block_start','index':0,'content_block':{'type':'text','text':''}})
                sse(self,'content_block_delta',{'type':'content_block_delta','index':0,'delta':{'type':'text_delta','text':'PONG'}})
                sse(self,'content_block_stop',{'type':'content_block_stop','index':0})
                sse(self,'message_delta',{'type':'message_delta','delta':{'stop_reason':'end_turn','stop_sequence':None},'usage':{'output_tokens':1}})
                sse(self,'message_stop',{'type':'message_stop'}); self.wfile.flush(); return
            out={'id':'msg_stub','type':'message','role':'assistant','model':body.get('model','stub'),'content':[{'type':'text','text':'PONG'}],'stop_reason':'end_turn','stop_sequence':None,'usage':{'input_tokens':1,'output_tokens':1}}
            b=json.dumps(out).encode(); self.send_response(200); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b); return
        self.send_response(404); self.end_headers()
    def do_GET(self):
        b=json.dumps({'object':'list','data':[{'id':'stub','object':'model'}]}).encode()
        self.send_response(200); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
ThreadingHTTPServer(('127.0.0.1',int(sys.argv[1])),H).serve_forever()
