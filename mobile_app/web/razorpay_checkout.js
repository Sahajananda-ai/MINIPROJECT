// Razorpay Checkout bridge for the Flutter web build.
//
// Flutter cannot show Razorpay's hosted sheet by itself, so this small wrapper
// loads Checkout.js on first use and resolves a promise with a JSON string.
// The values it returns are only a claim: the backend verifies the signature
// with the key secret before it issues a pickup pass.
(function () {
  function loadCheckout(done) {
    if (window.Razorpay) return done();

    var script = document.createElement('script');
    script.src = 'https://checkout.razorpay.com/v1/checkout.js';
    script.onload = function () { done(); };
    script.onerror = function () { done(new Error('Razorpay Checkout could not be loaded. Check your connection.')); };
    document.head.appendChild(script);
  }

  window.savebitePay = function (optionsJson) {
    return new Promise(function (resolve) {
      var settle = function (payload) { resolve(JSON.stringify(payload)); };

      var options;
      try {
        options = JSON.parse(optionsJson);
      } catch (e) {
        return settle({ status: 'failed', error: 'Invalid payment options.' });
      }

      loadCheckout(function (error) {
        if (error) return settle({ status: 'failed', error: error.message });

        try {
          var checkout = new window.Razorpay({
            key: options.key_id,
            order_id: options.order_id,
            amount: options.amount,
            currency: options.currency || 'INR',
            name: options.name || 'SaveBite',
            description: options.description || 'Surplus Mystery Box',
            prefill: options.prefill || {},
            theme: { color: options.theme_color || '#006C5B' },
            handler: function (response) {
              settle({
                status: 'success',
                razorpay_payment_id: response.razorpay_payment_id,
                razorpay_order_id: response.razorpay_order_id,
                razorpay_signature: response.razorpay_signature
              });
            },
            modal: {
              escape: true,
              confirm_close: true,
              ondismiss: function () { settle({ status: 'cancelled' }); }
            }
          });

          checkout.on('payment.failed', function (response) {
            var detail = (response && response.error) || {};
            settle({ status: 'failed', error: detail.description || 'The payment failed.' });
          });

          checkout.open();
        } catch (e) {
          settle({ status: 'failed', error: e.message });
        }
      });
    });
  };
})();
