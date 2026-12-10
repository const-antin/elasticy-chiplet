#[context_macro]
pub struct AGen {
    output: Sender<Message>,
}

impl AGen {
    pub fn new(output: Sender<Message>) -> Self {
        Self { output }
    }

    pub fn run(&mut self) {
        loop {
            match self.output.recv() {
                Ok(message) => self.output.send(message),
                Err(_) => break,
            }
        }
    }
}

#[context_macro]
pub struct DynAGen {
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl DynAGen {
    pub fn new(output: Sender<Message>) -> Self {
        Self { output }
    }

    pub fn run(&mut self) {
        loop {
            match self.output.recv() {
                Ok(message) => self.output.send(message),
                Err(_) => break,
            }
        }
    }
}

pub struct RandomAGen {
    input: Receiver<Message>,
    output: Sender<Message>,
}

impl RandomAGen {
    pub fn new(input: Receiver<Message>, output: Sender<Message>) -> Self {
        Self { input, output }
    }

    pub fn run(&mut self) {
        loop {
            match self.output.recv() {
                Ok(message) => self.output.send(message),
                Err(_) => break,
            }
        }
    }
}